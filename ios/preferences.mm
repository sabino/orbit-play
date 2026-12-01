#import "preferences.hpp"
#import "theme.hpp"
#import "library.hpp"
#import "player.hpp"

#include <algorithm>

NSString *const OrbitPreferencesChanged = @"OrbitPreferencesChanged";
NSString *const OrbitFullscreenPreference = @"OrbitFullscreen";
NSString *const OrbitExternalVideoPreference = @"OrbitExternalVideo";
NSString *const OrbitShowStatsPreference = @"OrbitShowStats";

namespace {
NSString *const InterfaceKey = @"OrbitInterfaceLanguage";
NSString *const StoreKey = @"OrbitStoreLanguage";
NSString *const ResolutionKey = @"OrbitStreamResolution";
NSString *const FPSKey = @"OrbitStreamFPS";
NSString *const BitrateKey = @"OrbitStreamBitrate";
constexpr int frameRates[] = {0, 30, 60};
constexpr int bitrates[] = {0, 2000, 4000, 8000, 12000, 20000};

NSUserDefaults *settings() { return [NSUserDefaults standardUserDefaults]; }

NSArray<NSString *> *languages() { return @[@"", @"en-US", @"pt-BR", @"es-MX"]; }
NSArray<NSString *> *languageNames() {
    return @[OrbitText(@"System"), @"English", @"Português (Brasil)", @"Español (Latinoamérica)"];
}

NSString *resolveLanguage(NSString *key) {
    NSString *selected = [settings() stringForKey:key] ?: @"";
    if (selected.length) return selected;
    NSString *language = [[NSLocale preferredLanguages] firstObject] ?: @"en-US";
    auto parts = [language componentsSeparatedByString:@"-"];
    NSString *base = language.lowercaseString;
    if ([base hasPrefix:@"pt"]) return @"pt-BR";
    if ([base hasPrefix:@"es"]) return @"es-MX";
    return parts.count > 1 ? language : @"en-US";
}

void changed(NSString *key) {
    [[NSNotificationCenter defaultCenter] postNotificationName:OrbitPreferencesChanged object:key];
}

NSArray<NSString *> *themeNames() {
    return @[OrbitText(@"Aqua"), OrbitText(@"Amber"), OrbitText(@"Lavender"),
             OrbitText(@"Mint"), OrbitText(@"Rose"), @"Xbox", @"PS5"];
}

NSArray<NSString *> *resolutions() { return @[@"720p", @"1080p", @"1080p HQ"]; }
NSArray<NSString *> *frameRateNames() { return @[OrbitText(@"Automatic"), @"30 fps", @"60 fps"]; }
NSArray<NSString *> *bitrateNames() {
    return @[OrbitText(@"Automatic"), @"2 Mbps", @"4 Mbps", @"8 Mbps", @"12 Mbps", @"20 Mbps"];
}
NSUInteger selection(NSString *key, NSUInteger count) {
    NSInteger index = [settings() integerForKey:key];
    return index >= 0 && (NSUInteger)index < count ? (NSUInteger)index : 0;
}
}

NSString *OrbitAppLanguage() { return resolveLanguage(InterfaceKey); }
NSString *OrbitStoreLanguage() { return resolveLanguage(StoreKey); }
BOOL OrbitFullscreen() { return [settings() boolForKey:OrbitFullscreenPreference]; }
BOOL OrbitExternalVideo() {
    return ![settings() objectForKey:OrbitExternalVideoPreference] ||
           [settings() boolForKey:OrbitExternalVideoPreference];
}
NSInteger OrbitStreamResolution() { return selection(ResolutionKey, resolutions().count); }
int OrbitStreamFPS() { return frameRates[selection(FPSKey, sizeof(frameRates) / sizeof(*frameRates))]; }
int OrbitStreamBitrate() { return bitrates[selection(BitrateKey, sizeof(bitrates) / sizeof(*bitrates))]; }
BOOL OrbitShowStats() { return [settings() boolForKey:OrbitShowStatsPreference]; }
void OrbitSetShowStats(BOOL show) {
    [settings() setBool:show forKey:OrbitShowStatsPreference];
    changed(OrbitShowStatsPreference);
}

NSString *OrbitText(NSString *key) {
    if (!key.length) return key;
    static NSDictionary *translations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [[NSBundle mainBundle] pathForResource:@"OrbitStrings" ofType:@"plist"];
        translations = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    });
    NSString *base = [[OrbitAppLanguage() componentsSeparatedByString:@"-"] firstObject];
    return translations[base][key] ?: key;
}

@implementation OrbitPreferences {
    UITableView *_table;
    NSArray<NSString *> *_sections;
    NSArray<NSArray<NSString *> *> *_rows;
}

- (BOOL)prefersStatusBarHidden { return self.inGame || OrbitFullscreen(); }

- (void)loadView {
    _table = [[UITableView alloc] initWithFrame:CGRectMake(0,0,0,0) style:UITableViewStyleGrouped];
    _table.dataSource = self;
    _table.delegate = self;
    _table.backgroundColor = OrbitColor(OrbitCanvas);
    _table.separatorColor = OrbitColor(OrbitDivider);
    self.view = _table;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self update];
}

- (void)update {
    self.title = OrbitText(@"Preferences");
    OrbitStyleNavigation(self.navigationController.navigationBar);
    _table.backgroundColor = OrbitColor(OrbitCanvas);
    _table.separatorColor = OrbitColor(OrbitDivider);
    self.view.tintColor = OrbitColor(OrbitHighlight);
    if (self.inGame)
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:OrbitText(@"Done")
            style:UIBarButtonItemStyleDone target:self action:@selector(close)];

    NSArray *modes = OrbitControlModes();
    NSInteger control = std::clamp([settings() integerForKey:OrbitControlsPreference], (NSInteger)0,
        (NSInteger)modes.count - 1);
    NSUInteger theme = OrbitThemeIndex();
    NSUInteger app = [languages() indexOfObject:[settings() stringForKey:InterfaceKey] ?: @""];
    NSUInteger store = [languages() indexOfObject:[settings() stringForKey:StoreKey] ?: @""];
    auto row = ^NSString *(NSString *name, NSString *value) {
        return [NSString stringWithFormat:@"%@  ·  %@", OrbitText(name), value];
    };
    _sections = @[OrbitText(@"Appearance"), OrbitText(@"Language"), OrbitText(@"Play"), OrbitText(@"Streaming")];
    _rows = @[@[row(@"Theme", themeNames()[theme]), row(@"Fullscreen library", OrbitText(OrbitFullscreen() ? @"On" : @"Off"))],
              @[row(@"App language", languageNames()[app == NSNotFound ? 0 : app]),
                row(@"Game information language", languageNames()[store == NSNotFound ? 0 : store])],
              @[row(@"Touch controls", modes[control]),
                row(@"AirPlay & external display", OrbitText(OrbitExternalVideo() ? @"Game only" : @"Mirror iPad")),
                OrbitText(@"Browse library")],
              @[row(@"Resolution", resolutions()[OrbitStreamResolution()]),
                row(@"Frame rate", frameRateNames()[selection(FPSKey, frameRateNames().count)]),
                row(@"Video bitrate", bitrateNames()[selection(BitrateKey, bitrateNames().count)]),
                row(@"Nerd stats", OrbitText(OrbitShowStats() ? @"On" : @"Off"))]];
    [_table reloadData];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return _rows.count; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return section == 2 && !self.browseLibrary ? 2 : _rows[section].count;
}
- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    UILabel *title = [UILabel new];
    title.font = [UIFont boldSystemFontOfSize:14];
    title.textColor = OrbitColor(OrbitSecondary);
    title.text = [@"   " stringByAppendingString:_sections[section]];
    return title;
}
- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section { return 36; }
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"preference"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"preference"];
    cell.textLabel.text = _rows[path.section][path.row];
    OrbitStyleCell(cell);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)select:(NSString *)title message:(NSString *)message labels:(NSArray<NSString *> *)labels
       checked:(NSUInteger)checked finish:(void (^)(NSUInteger index))finish {
    OrbitPresentMenu(self, OrbitText(title), OrbitText(message), labels, checked, [title isEqualToString:@"Theme"],
        ^(NSUInteger index) { finish(index); [self update]; });
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section == 0 && path.row == 0) {
        [self select:@"Theme" message:nil labels:themeNames() checked:OrbitThemeIndex() finish:^(NSUInteger index) {
            [settings() setInteger:index forKey:OrbitThemePreference]; changed(OrbitThemePreference);
        }];
    } else if (path.section == 0) {
        [settings() setBool:!OrbitFullscreen() forKey:OrbitFullscreenPreference];
        changed(OrbitFullscreenPreference);
        [self update];
    } else if (path.section == 1) {
        NSString *key = path.row == 0 ? InterfaceKey : StoreKey;
        NSString *title = path.row == 0 ? @"App language" : @"Game information language";
        [self select:title message:path.row == 0 ? nil : @"Changes Store titles and descriptions when a translation is available."
            labels:languageNames() checked:[languages() indexOfObject:[settings() stringForKey:key] ?: @""]
            finish:^(NSUInteger index) { [settings() setObject:languages()[index] forKey:key]; changed(key); }];
    } else if (path.section == 3) {
        if (path.row == 3) {
            OrbitSetShowStats(!OrbitShowStats());
            [self update];
            return;
        }
        NSString *title = @[@"Resolution", @"Frame rate", @"Video bitrate"][path.row];
        NSString *key = @[ResolutionKey, FPSKey, BitrateKey][path.row];
        NSArray *labels = @[resolutions(), frameRateNames(), bitrateNames()][path.row];
        [self select:title
            message:@"Applies to the next stream. Xbox Cloud determines the delivered quality."
            labels:labels checked:selection(key, labels.count)
            finish:^(NSUInteger index) { [settings() setInteger:index forKey:key]; changed(key); }];
    } else if (path.row == 0) {
        [self select:@"Touch controls" message:nil labels:OrbitControlModes()
            checked:[settings() integerForKey:OrbitControlsPreference] finish:^(NSUInteger index) {
                [settings() setInteger:index forKey:OrbitControlsPreference]; changed(OrbitControlsPreference);
            }];
    } else if (path.row == 1) {
        [self select:@"AirPlay & external display"
            message:@"Choose an AirPlay display in Control Center and turn on Mirroring. Game only sends the picture to a connected display and leaves your controls on the iPad."
            labels:@[OrbitText(@"Mirror iPad"), OrbitText(@"Game only")] checked:OrbitExternalVideo()
            finish:^(NSUInteger index) { [settings() setBool:index == 1 forKey:OrbitExternalVideoPreference]; changed(OrbitExternalVideoPreference); }];
    } else if (self.browseLibrary) {
        self.browseLibrary();
    }
}

@end
