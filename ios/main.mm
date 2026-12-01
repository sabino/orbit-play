#import <UIKit/UIKit.h>
#import "theme.hpp"
#import "player.hpp"
#import "library.hpp"
#import "diagnostics.hpp"
#import "preferences.hpp"
#import "cache.hpp"

#include "../src/core/auth.hpp"
#include "../src/core/catalog.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
#include <stdexcept>
#include <thread>

namespace {
NSString *const LegacyAccount = @"Microsoft account";
NSString *const AccountsKey = @"OrbitAccounts";
NSString *const DefaultAccountKey = @"OrbitDefaultAccount";
NSString *const ViewKey = @"OrbitLibraryView";
NSString *const SortKey = @"OrbitLibrarySort";
NSString *const FavoritesKey = @"OrbitFavorites";
NSString *const ShowFavoritesKey = @"OrbitShowFavorites";
NSString *const PlayedKey = @"OrbitPlayedLocally";
NSString *const DirectPlayKey = @"OrbitDirectPlay";

enum OrbitSort { NameAscending, NameDescending, ReleaseNewest, ReleaseOldest, RecentlyPlayed, FavoritesFirst };

NSString *text(const std::string& value) { return @(value.c_str()) ?: @""; }
std::string utf8(NSString *value) { return value.UTF8String ?: ""; }
NSUserDefaults *prefs() { return [NSUserDefaults standardUserDefaults]; }
NSString *gameName(const gnx::Game& game) { return text(game.name.empty() ? game.title_id : game.name); }
std::string gameKey(const gnx::Game& game) {
    return game.product_id.empty() ? "title/" + game.title_id : "product/" + gnx::search_key(game.product_id);
}

struct Entry {
    gnx::Game display;
    std::map<std::string, gnx::Game> offers;
};
using Catalogs = std::map<std::string, std::vector<gnx::Game>>;

std::vector<gnx::Game> accountCatalog(gnx::XboxAuth& auth, gnx::Http& http) {
    auto credentials = auth.fetch_streaming_credentials();
    auto games = gnx::fetch_catalog(http, credentials.cloud);
    if (credentials.cloud_f2p) {
        try { gnx::merge_ad_supported(games, gnx::fetch_catalog(http, *credentials.cloud_f2p)); }
        catch (const std::exception&) {}
    }
    games.erase(std::remove_if(games.begin(), games.end(),
        [](const gnx::Game& game) { return !game.playable(); }), games.end());
    return games;
}

NSString *availability(const gnx::Game& game) {
    if (game.owned) return OrbitText(@"Owned");
    if (game.in_subscription) return @"Game Pass";
    return OrbitText(@"With ads");
}

NSString *safeError(const std::exception& error) {
    std::string message(error.what());
    for (const char *prefix : {"device code failed with HTTP ", "token refresh failed with HTTP ",
                               "Token refresh failed with HTTP ", "XSTS user authenticate failed with HTTP ",
                               "XSTS authorize failed with HTTP ", "streaming login xgpuweb failed with HTTP ",
                               "titles request failed with HTTP "}) {
        const size_t start = std::strlen(prefix);
        if (message.compare(0, start, prefix) != 0) continue;
        const size_t end = message.find_first_not_of("0123456789", start);
        return text(message.substr(0, end));
    }
    for (const char *prefix : {"HTTPS request to ", "Could not read the sign-in from Keychain",
                               "Could not save the sign-in to Keychain", "Could not remove the sign-in from Keychain",
                               "saved login expired", "Sign-in code expired", "Account sign-in is required"}) {
        if (message.compare(0, std::strlen(prefix), prefix) == 0) return OrbitText(text(message));
    }
    return OrbitText(@"Xbox Cloud could not complete the request.");
}
}

@interface CloudController : UIViewController<UISearchBarDelegate>
- (void)checkConnection;
- (void)previewControls;
@end

@implementation CloudController {
    dispatch_queue_t _worker;
    std::atomic<bool> _cancel;
    std::unique_ptr<gnx::XboxAuth> _streamAuth;
    CloudPlayer *_livePlayer;
    Catalogs _catalogs;
    std::map<std::string, Entry> _entries;
    NSMutableDictionary<NSString *, NSDictionary *> *_accounts;
    NSMutableDictionary<NSString *, NSDate *> *_played;
    NSMutableSet<NSString *> *_favorites;
    NSString *_defaultAccount;
    UILabel *_status, *_signInCode, *_hudDate, *_hudTime;
    UIButton *_accountButton, *_favoritesButton;
    UISearchBar *_search;
    OrbitLibrary *_library;
    UIStackView *_fullscreenToolbar;
    NSUInteger _metadataRevision;
    NSTimer *_controllerTimer;
    OrbitPadKeys _padKeys;
    NSInteger _footerFocus;
    NSTimeInterval _hudLastMinute;
    NSDateFormatter *_dateFormat, *_timeFormat;
    OrbitViewMode _mode;
    OrbitSort _sort;
    BOOL _busy, _showFavorites, _directPlay, _signingIn;
    NSString *_failedAccounts, *_accountIssue;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Orbit Play";
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    self.view.tintColor = OrbitColor(OrbitHighlight);
    self.automaticallyAdjustsScrollViewInsets = NO;
    _worker = dispatch_queue_create("pro.sabino.xcloud.network", DISPATCH_QUEUE_SERIAL);
    _cancel.store(false);
    _accounts = [[prefs() dictionaryForKey:AccountsKey] mutableCopy];
    if (!_accounts) _accounts = [NSMutableDictionary new];
    if (!_accounts[LegacyAccount])
        _accounts[LegacyAccount] = @{@"name": OrbitText(@"Microsoft account")};
    _defaultAccount = [prefs() stringForKey:DefaultAccountKey] ?: LegacyAccount;
    _favorites = [NSMutableSet setWithArray:[prefs() arrayForKey:FavoritesKey] ?: @[]];
    _played = [[prefs() dictionaryForKey:PlayedKey] mutableCopy] ?: [NSMutableDictionary new];
    _showFavorites = [prefs() boolForKey:ShowFavoritesKey];
    _directPlay = [prefs() boolForKey:DirectPlayKey];
    _mode = [prefs() objectForKey:ViewKey] ? (OrbitViewMode)std::clamp([prefs() integerForKey:ViewKey], (NSInteger)0, (NSInteger)3) : OrbitTiles;
    _sort = (OrbitSort)std::clamp([prefs() integerForKey:SortKey], (NSInteger)0, (NSInteger)5);

    _search = [UISearchBar new];
    _search.delegate = self;
    _search.placeholder = OrbitText(@"Search cloud games");
    _search.barStyle = UIBarStyleBlack;
    _search.translucent = NO;
    [self.view addSubview:_search];
    _favoritesButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _favoritesButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [_favoritesButton addTarget:self action:@selector(toggleFavoriteFilter) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_favoritesButton];

    _status = [UILabel new];
    _status.font = [UIFont systemFontOfSize:15];
    _status.numberOfLines = 2;
    _status.textColor = OrbitColor(OrbitSecondary);
    [self.view addSubview:_status];

    _hudDate = [UILabel new];
    _hudTime = [UILabel new];
    for (UILabel *part in @[_hudDate, _hudTime]) {
        part.textAlignment = NSTextAlignmentRight;
        part.adjustsFontSizeToFitWidth = YES;
        part.minimumScaleFactor = .7;
        [self.view addSubview:part];
    }
    _hudDate.font = [UIFont systemFontOfSize:13];
    _hudTime.font = [UIFont monospacedDigitSystemFontOfSize:20 weight:UIFontWeightSemibold];

    _signInCode = [UILabel new];
    _signInCode.font = [UIFont boldSystemFontOfSize:40];
    _signInCode.textColor = OrbitColor(OrbitHighlight);
    _signInCode.hidden = YES;
    [self.view addSubview:_signInCode];

    _accountButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_accountButton setTitle:OrbitText(@"Sign in with Microsoft") forState:UIControlStateNormal];
    _accountButton.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [_accountButton addTarget:self action:@selector(accountButtonAction) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_accountButton];

    _library = [OrbitLibrary new];
    __weak CloudController *weakSelf = self;
    _library.openItem = ^(NSString *identifier) { [weakSelf openGame:identifier]; };
    _library.favoriteItem = ^(NSString *identifier) { [weakSelf toggleFavorite:identifier]; };
    [self.view addSubview:_library];
    _fullscreenToolbar = [UIStackView new];
    _fullscreenToolbar.axis = UILayoutConstraintAxisHorizontal;
    _fullscreenToolbar.distribution = UIStackViewDistributionFillEqually;
    _fullscreenToolbar.spacing = 12;
    [self.view addSubview:_fullscreenToolbar];
    _footerFocus = -1;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(preferencesChanged:)
        name:OrbitPreferencesChanged object:nil];
    [self applyChrome];
    [self refreshSigningIn:nil];
}

- (BOOL)fullLibrary { return OrbitFullscreen() || _mode == OrbitBigPicture; }
- (BOOL)prefersStatusBarHidden { return [self fullLibrary]; }

- (void)updateHUD {
    if (![self fullLibrary]) return;
    NSDate *now = [NSDate date];
    NSTimeInterval minute = std::floor(now.timeIntervalSince1970 / 60);
    if (_hudLastMinute == minute) return;
    _hudLastMinute = minute;
    _hudDate.text = [_dateFormat stringFromDate:now];
    _hudTime.text = [_timeFormat stringFromDate:now];
}

- (void)highlightFooter {
    NSArray<UIView *> *buttons = _fullscreenToolbar.arrangedSubviews;
    for (NSInteger index = 0; index < (NSInteger)buttons.count; ++index) {
        UIView *button = buttons[index];
        button.layer.borderWidth = index == _footerFocus ? 2 : 0;
        button.layer.borderColor = OrbitColor(OrbitHighlight).CGColor;
        button.layer.cornerRadius = 5;
    }
}

- (UIButton *)toolbarButton:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:OrbitText(title) forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.backgroundColor = OrbitColor(OrbitRaised);
    button.tintColor = OrbitColor(OrbitHighlight);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)applyChrome {
    UIColor *accent = OrbitColor(OrbitHighlight);
    self.view.tintColor = accent;
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    self.view.window.backgroundColor = OrbitColor(OrbitCanvas);
    _status.textColor = OrbitColor(OrbitSecondary);
    _signInCode.textColor = accent;
    _hudDate.textColor = OrbitColor(OrbitSecondary);
    _hudTime.textColor = OrbitColor(OrbitForeground);
    _hudDate.hidden = _hudTime.hidden = ![self fullLibrary];
    if (!_hudTime.hidden) {
        _dateFormat = [NSDateFormatter new];
        _dateFormat.locale = [[NSLocale alloc] initWithLocaleIdentifier:OrbitAppLanguage()];
        _dateFormat.dateStyle = NSDateFormatterMediumStyle;
        _timeFormat = [NSDateFormatter new];
        _timeFormat.timeStyle = NSDateFormatterShortStyle;
        _hudLastMinute = -1;
        [self updateHUD];
    }
    OrbitStyleNavigation(self.navigationController.navigationBar);
    OrbitStyleSearch(_search);
    [_library applyTheme];
    _search.placeholder = OrbitText(@"Search cloud games");
    if (!_signingIn) [_accountButton setTitle:OrbitText(@"Sign in with Microsoft") forState:UIControlStateNormal];
    else [_accountButton setTitle:OrbitText(@"Cancel") forState:UIControlStateNormal];
    self.navigationItem.leftBarButtonItems = _livePlayer.isBrowsing ?
        @[[self bar:OrbitText(@"Accounts") action:@selector(showAccounts)], [self gap],
          [self bar:OrbitText(@"Resume game") action:@selector(resumeGame)]] :
        @[[self bar:OrbitText(@"Accounts") action:@selector(showAccounts)]];
    self.navigationItem.rightBarButtonItems = @[[self bar:OrbitText(@"Options") action:@selector(showOptions)],
        [self gap], [self bar:OrbitText(@"Sort") action:@selector(showSort)], [self gap], [self bar:OrbitText(@"View") action:@selector(showViews)]];
    for (UIView *button in [_fullscreenToolbar.arrangedSubviews copy]) {
        [_fullscreenToolbar removeArrangedSubview:button];
        [button removeFromSuperview];
    }
    [_fullscreenToolbar addArrangedSubview:[self toolbarButton:OrbitText(@"Accounts") action:@selector(showAccounts)]];
    [_fullscreenToolbar addArrangedSubview:[self toolbarButton:OrbitText(@"View") action:@selector(showViews)]];
    [_fullscreenToolbar addArrangedSubview:[self toolbarButton:OrbitText(@"Sort") action:@selector(showSort)]];
    [_fullscreenToolbar addArrangedSubview:[self toolbarButton:OrbitText(@"Options") action:@selector(showOptions)]];
    if (_livePlayer.isBrowsing)
        [_fullscreenToolbar addArrangedSubview:[self toolbarButton:OrbitText(@"Resume game") action:@selector(resumeGame)]];
    _fullscreenToolbar.hidden = ![self fullLibrary];
    if (_mode != OrbitBigPicture || _footerFocus >= (NSInteger)_fullscreenToolbar.arrangedSubviews.count)
        _footerFocus = -1;
    [self highlightFooter];
    if (self.navigationController.topViewController == self)
        [self.navigationController setNavigationBarHidden:[self fullLibrary] animated:NO];
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    [self.view setNeedsLayout];
}

- (void)preferencesChanged:(NSNotification *)notice {
    if ([notice.object isEqual:OrbitShowStatsPreference]) return;
    [self applyChrome];
    if ([notice.object isEqual:@"OrbitStoreLanguage"]) [self refreshMetadata];
    if (!_busy && !_signingIn) [self presentLibrary];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyChrome];
}

- (UIBarButtonItem *)gap {
    UIBarButtonItem *gap = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFixedSpace
        target:nil action:NULL];
    gap.width = 14;
    return gap;
}

- (UIBarButtonItem *)bar:(NSString *)title action:(SEL)action {
    return [[UIBarButtonItem alloc] initWithTitle:OrbitText(title) style:UIBarButtonItemStylePlain target:self action:action];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width, height = self.view.bounds.size.height;
    CGFloat top = self.topLayoutGuide.length + 8;
    _hudTime.frame = CGRectMake(width - 148, top, 124, 24);
    _hudDate.frame = CGRectMake(width - 198, top + 24, 174, 20);
    if ([self fullLibrary] && _mode != OrbitBigPicture) top += 46;
    _search.frame = CGRectMake(width - 326, top, 302, 44);
    _favoritesButton.frame = CGRectMake(width - 446, top, 110, 44);
    _status.frame = CGRectMake(24, top, width - 480, 44);
    BOOL hasLibrary = !_entries.empty() && !_signingIn;
    _library.hidden = !hasLibrary;
    _search.hidden = !hasLibrary || _mode == OrbitBigPicture;
    _favoritesButton.hidden = !hasLibrary;
    if (_search.hidden) {
        CGFloat hud = _mode == OrbitBigPicture ? 184 : 0;
        _status.frame = CGRectMake(24, top, width - hud - (hasLibrary ? 164 : 48), 44);
        _favoritesButton.frame = CGRectMake(width - hud - 134, top, 110, 44);
    }
    CGFloat footer = [self fullLibrary] ? 52 : 0;
    _library.frame = CGRectMake(24, top + 52, width - 48, std::max<CGFloat>(1, height - top - 69 - footer));
    _fullscreenToolbar.frame = CGRectMake(24, height - 51, width - 48, 42);
    _signInCode.frame = CGRectMake(24, top + 58, width - 48, 72);
    _accountButton.frame = CGRectMake(24, top + (_signingIn ? 139 : 58), 206, 44);
    _accountButton.hidden = hasLibrary || (_busy && !_signingIn);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_controllerTimer invalidate];
    _padKeys = {};
    _controllerTimer = [NSTimer scheduledTimerWithTimeInterval:.10 target:self
        selector:@selector(readController:) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.navigationController.topViewController != self)
        [self.navigationController setNavigationBarHidden:NO animated:animated];
    [_controllerTimer invalidate];
    _controllerTimer = nil;
}

- (void)readController:(NSTimer *)timer {
    [self updateHUD];
    unsigned keys = _padKeys.pressed();
    if (!keys || _mode != OrbitBigPicture || self.navigationController.topViewController != self ||
        self.presentedViewController || self.navigationController.presentedViewController || _signingIn) return;
    if (_footerFocus < 0 && !(keys & OrbitPadDown)) {
        [_library handlePadKeys:keys];
        return;
    }
    NSArray<UIView *> *buttons = _fullscreenToolbar.arrangedSubviews;
    if (_footerFocus < 0) _footerFocus = 0;
    else if (keys & (OrbitPadUp | OrbitPadBack)) _footerFocus = -1;
    else if (keys & OrbitPadLeft) _footerFocus = std::max<NSInteger>(0, _footerFocus - 1);
    else if (keys & OrbitPadRight) _footerFocus = std::min<NSInteger>(buttons.count - 1, _footerFocus + 1);
    else if (keys & OrbitPadAccept) [(UIButton *)buttons[_footerFocus] sendActionsForControlEvents:UIControlEventTouchUpInside];
    [self highlightFooter];
}

- (void)saveAccounts {
    [prefs() setObject:_accounts forKey:AccountsKey];
    if (_defaultAccount) [prefs() setObject:_defaultAccount forKey:DefaultAccountKey];
    else [prefs() removeObjectForKey:DefaultAccountKey];
}

- (NSString *)accountName:(NSString *)account {
    return _accounts[account][@"name"] ?: OrbitText(@"Microsoft account");
}

- (NSArray<NSString *> *)orderedAccounts:(NSArray<NSString *> *)accounts {
    return [accounts sortedArrayUsingComparator:^NSComparisonResult(NSString *left, NSString *right) {
        if ([left isEqualToString:right]) return NSOrderedSame;
        if ([left isEqualToString:_defaultAccount]) return NSOrderedAscending;
        if ([right isEqualToString:_defaultAccount]) return NSOrderedDescending;
        NSComparisonResult order = [[self accountName:left] localizedCaseInsensitiveCompare:[self accountName:right]];
        return order == NSOrderedSame ? [left compare:right] : order;
    }];
}

- (void)finishRefresh {
    _signingIn = _busy = NO;
    _signInCode.text = nil;
    _signInCode.hidden = YES;
    _accountButton.enabled = YES;
    [_accountButton setTitle:OrbitText(@"Sign in with Microsoft") forState:UIControlStateNormal];
    [self rebuildEntries];
    [self applyChrome];
}

- (void)refreshSigningIn:(NSString *)accountToSignIn {
    if (_busy || _livePlayer) return;
    auto requestLocale = [self storeLocale];
    ++_metadataRevision;
    _busy = YES;
    _signingIn = accountToSignIn != nil;
    _cancel.store(false);
    _status.text = _signingIn ? OrbitText(@"Requesting a Microsoft sign-in code…") : OrbitText(@"Loading cloud libraries…");
    [_accountButton setTitle:OrbitText(@"Cancel") forState:UIControlStateNormal];
    [self.view setNeedsLayout];
    NSDictionary<NSString *, NSDictionary *> *snapshot = [_accounts copy];
    NSArray<NSString *> *keys = [self orderedAccounts:snapshot.allKeys];

    dispatch_async(_worker, ^{
        @autoreleasepool {
            Catalogs catalogs;
            NSMutableDictionary<NSString *, NSDictionary *> *ready = [snapshot mutableCopy];
            NSMutableArray<NSString *> *failed = [NSMutableArray new];
            NSString *signInError = nil;
            NSString *accountIssue = nil;
            gnx::Http http;
            http.set_abort_flag(&_cancel);
            if (accountToSignIn) {
                try {
                    gnx::XboxAuth auth(utf8(accountToSignIn));
                    auth.set_abort_flag(&_cancel);
                    [self authorize:auth];
                    ready[accountToSignIn] = snapshot[accountToSignIn] ?: @{@"name": OrbitText(@"Microsoft account")};
                } catch (const std::exception& error) {
                    signInError = _cancel.load() ? OrbitText(@"Sign-in cancelled.") : safeError(error);
                }
            }
            if (signInError) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self finishRefresh];
                    _status.text = signInError;
                });
                return;
            }
            if (accountToSignIn) {
                NSDictionary *record = ready[accountToSignIn];
                dispatch_async(dispatch_get_main_queue(), ^{
                    _accounts[accountToSignIn] = record;
                    [self saveAccounts];
                    _signingIn = NO;
                    _signInCode.text = nil;
                    _signInCode.hidden = YES;
                    [self.view setNeedsLayout];
                });
            }

            NSArray<NSString *> *loadKeys = (accountToSignIn && ![keys containsObject:accountToSignIn]) ?
                [keys arrayByAddingObject:accountToSignIn] : keys;
            for (NSString *slot in loadKeys) {
                if (_cancel.load()) break;
                @autoreleasepool {
                    try {
                        gnx::XboxAuth auth(utf8(slot));
                        auth.set_abort_flag(&_cancel);
                        if (!auth.has_saved_login()) {
                            if (snapshot[slot][@"xuid"] || ![slot isEqualToString:LegacyAccount]) {
                                [failed addObject:ready[slot][@"name"] ?: OrbitText(@"Microsoft account")];
                                if (!accountIssue) accountIssue = OrbitText(@"Account sign-in is required. Open Accounts.");
                            }
                            else [ready removeObjectForKey:slot];
                            continue;
                        }
                        if (!ready[slot][@"xuid"]) {
                            try {
                                auto profile = auth.fetch_profile();
                                NSMutableDictionary *record = [ready[slot] mutableCopy];
                                if (!profile.gamertag.empty()) record[@"name"] = text(profile.gamertag);
                                if (!profile.user_id.empty()) record[@"xuid"] = text(profile.user_id);
                                ready[slot] = record;
                            } catch (const std::exception&) {}
                        }
                        if (![ready[slot][@"hidden"] boolValue]) catalogs[utf8(slot)] = accountCatalog(auth, http);
                    } catch (const std::exception& error) {
                        [failed addObject:ready[slot][@"name"] ?: OrbitText(@"Microsoft account")];
                        if (!accountIssue) accountIssue = safeError(error);
                    }
                }
            }
            if (accountToSignIn && ready[accountToSignIn][@"xuid"]) {
                NSString *userID = ready[accountToSignIn][@"xuid"];
                for (NSString *existing in keys) {
                    if ([existing isEqualToString:accountToSignIn] ||
                        ![ready[existing][@"xuid"] isEqualToString:userID]) continue;
                    // A renewed token can share the old identity, history and preferences.
                    try {
                        gnx::XboxAuth duplicate(utf8(accountToSignIn));
                        duplicate.move_saved_login_to(utf8(existing));
                        auto found = catalogs.find(utf8(accountToSignIn));
                        if (found != catalogs.end() && ![ready[existing][@"hidden"] boolValue])
                            catalogs[utf8(existing)] = std::move(found->second);
                        catalogs.erase(utf8(accountToSignIn));
                        [ready removeObjectForKey:accountToSignIn];
                    } catch (const std::exception&) {}
                    break;
                }
            }

            // Keep the first screen responsive while public catalog metadata loads.
            Catalogs initial = catalogs;
            NSDictionary *updated = [ready copy];
            NSString *warnings = failed.count ? [failed componentsJoinedByString:@", "] : nil;
            BOOL shouldCancel = _cancel.load();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (shouldCancel) { [self finishRefresh]; return; }
                _accounts = [updated mutableCopy];
                if (!_defaultAccount || !_accounts[_defaultAccount])
                    _defaultAccount = [self orderedAccounts:_accounts.allKeys].firstObject;
                [self saveAccounts];
                _failedAccounts = warnings;
                _accountIssue = accountIssue;
                _catalogs = initial;
                _signingIn = NO;
                [self rebuildEntries];
                if (!_entries.empty()) _status.text = OrbitText(@"Loading cover art and release dates…");
            });

            try {
                std::vector<gnx::Game *> games;
                for (auto& pair : catalogs) for (auto& game : pair.second) games.push_back(&game);
                if (!_cancel.load())
                    OrbitFetchStoreMetadata(http, games, requestLocale.first, requestLocale.second, false);
            } catch (const std::exception&) {}
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL localeChanged = [self storeLocale] != requestLocale;
                if (!_cancel.load() && !localeChanged) _catalogs = catalogs;
                [self finishRefresh];
                if (localeChanged) [self refreshMetadata];
            });
        }
    });
}

- (std::pair<std::string, std::string>)storeLocale {
    NSLocale *locale = [NSLocale currentLocale];
    NSString *country = [locale objectForKey:NSLocaleCountryCode] ?: @"US";
    NSString *language = OrbitStoreLanguage();
    auto market = utf8(country);
    auto lang = utf8(language);
    if (market.size() != 2) market = "US";
    if (lang.size() == 2) lang += "-" + market;
    if (!std::all_of(lang.begin(), lang.end(), [](unsigned char ch) { return std::isalnum(ch) || ch == '-'; }))
        lang = "en-US";
    return {market, lang};
}

- (void)refreshMetadata {
    if (_busy || _catalogs.empty()) return;
    NSUInteger revision = ++_metadataRevision;
    auto requestedLocale = [self storeLocale];
    for (auto& account : _catalogs) {
        for (auto& game : account.second) {
            game.name.clear();
            game.box_art_url.clear();
            game.hero_art_url.clear();
            game.release_date.clear();
        }
    }
    _entries.clear();
    [self rebuildEntries];
    auto snapshot = _catalogs;
    dispatch_async(_worker, ^{
        @autoreleasepool {
            auto updated = snapshot;
            try {
                gnx::Http http;
                std::vector<gnx::Game*> games;
                for (auto& account : updated) for (auto& game : account.second) games.push_back(&game);
                OrbitFetchStoreMetadata(http, games, requestedLocale.first, requestedLocale.second, false);
            } catch (const std::exception&) {}
            dispatch_async(dispatch_get_main_queue(), ^{
                if (revision != _metadataRevision || _busy) return;
                // A library or account action can remove an account while this
                // runs. Merge metadata only into the catalog still in use.
                for (auto& account : _catalogs) {
                    auto found = updated.find(account.first);
                    if (found == updated.end() || found->second.size() != account.second.size()) continue;
                    for (size_t i = 0; i < account.second.size(); ++i) {
                        auto& game = account.second[i];
                        const auto& store = found->second[i];
                        if (game.title_id != store.title_id || game.product_id != store.product_id) continue;
                        game.name = store.name;
                        game.box_art_url = store.box_art_url;
                        game.hero_art_url = store.hero_art_url;
                        game.release_date = store.release_date;
                    }
                }
                [self rebuildEntries];
            });
        }
    });
}

- (void)authorize:(gnx::XboxAuth&)auth {
    using namespace std::chrono;
    auto code = auth.request_device_code();
    NSURL *verification = [NSURL URLWithString:text(code.verification_uri)];
    if (![verification.scheme isEqualToString:@"https"] ||
        ![@[@"microsoft.com", @"www.microsoft.com", @"login.microsoftonline.com"]
            containsObject:verification.host.lowercaseString]) {
        throw std::runtime_error("Invalid Microsoft verification address");
    }
    NSString *instructions = [NSString stringWithFormat:OrbitText(@"On another device, open %@ and enter this code."), verification];
    NSString *userCode = text(code.user_code);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_cancel.load()) return;
        _status.text = instructions;
        _signInCode.text = userCode;
        _signInCode.hidden = NO;
    });

    auto deadline = steady_clock::now() + seconds(std::max(1, code.expires_in_secs));
    auto interval = seconds(std::max(1, code.interval_secs));
    auto next = steady_clock::now() + interval;
    while (!_cancel.load() && steady_clock::now() < deadline) {
        if (steady_clock::now() < next) {
            std::this_thread::sleep_for(milliseconds(125));
            continue;
        }
        auto result = auth.poll_device_code(code);
        if (result == gnx::PollResult::Authorized) {
            dispatch_async(dispatch_get_main_queue(), ^{
                _signInCode.text = nil;
                _signInCode.hidden = YES;
                _status.text = OrbitText(@"Signed in. Loading cloud libraries…");
            });
            return;
        }
        if (result == gnx::PollResult::Expired) break;
        if (result == gnx::PollResult::SlowDown) interval += seconds(5);
        next = steady_clock::now() + interval;
    }
    throw std::runtime_error(_cancel.load() ? "Cancelled" : "Sign-in code expired");
}

- (void)accountButtonAction {
    if (_signingIn) {
        _cancel.store(true);
        _signInCode.text = nil;
        _signInCode.hidden = YES;
        _accountButton.enabled = NO;
        return;
    }
    [self beginAddAccount];
}

- (void)beginAddAccount {
    if (_busy) return;
    NSString *slot = [@"account/" stringByAppendingString:[[NSClassFromString(@"NSUUID") UUID] UUIDString]];
    [self refreshSigningIn:slot];
}

- (void)rebuildEntries {
    // Keep details already fetched when rebuilding account visibility.
    auto previous = std::move(_entries);
    _entries.clear();
    for (const auto& account : _catalogs) {
        if ([_accounts[text(account.first)][@"hidden"] boolValue]) continue;
        for (const auto& game : account.second) {
            auto key = gameKey(game);
            auto& entry = _entries[key];
            bool empty = entry.offers.empty();
            auto existing = entry.offers.find(account.first);
            if (existing == entry.offers.end() || (existing->second.needs_ad_offering() && !game.needs_ad_offering()))
                entry.offers[account.first] = game;
            if (empty || (entry.display.name.empty() && !game.name.empty())) entry.display = game;
        }
    }
    for (auto& pair : _entries) {
        auto old = previous.find(pair.first);
        if (old == previous.end()) continue;
        pair.second.display.description = std::move(old->second.display.description);
        pair.second.display.publisher = std::move(old->second.display.publisher);
    }
    [self presentLibrary];
}

- (NSString *)historyKey:(NSString *)identifier account:(NSString *)slot {
    return [NSString stringWithFormat:@"%@|%@", slot, identifier];
}

- (NSDate *)lastPlayed:(NSString *)identifier entry:(const Entry&)entry {
    NSDate *latest = nil;
    for (const auto& offer : entry.offers) {
        NSDate *date = _played[[self historyKey:identifier account:text(offer.first)]];
        if (date && (!latest || [date compare:latest] == NSOrderedDescending)) latest = date;
    }
    return latest;
}

- (OrbitItem *)item:(NSString *)identifier entry:(const Entry&)entry {
    OrbitItem *item = [OrbitItem new];
    item.identifier = identifier;
    item.title = gameName(entry.display);
    item.coverURL = text(entry.display.box_art_url);
    item.heroURL = text(entry.display.hero_art_url);
    item.favorite = [_favorites containsObject:identifier];
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    if (!entry.display.release_date.empty()) [parts addObject:text(entry.display.release_date)];
    NSDate *last = [self lastPlayed:identifier entry:entry];
    if (last) {
        static NSDateFormatter *formatter;
        static NSString *formatterLanguage;
        NSString *appLanguage = OrbitAppLanguage();
        if (!formatter || ![formatterLanguage isEqualToString:appLanguage]) {
            formatterLanguage = appLanguage;
            formatter = [NSClassFromString(@"NSDateFormatter") new];
            formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:appLanguage];
            formatter.dateStyle = NSDateFormatterShortStyle;
        }
        [parts addObject:[NSString stringWithFormat:OrbitText(@"Played %@"), [formatter stringFromDate:last]]];
    }
    if (entry.offers.size() > 1) {
        [parts addObject:[NSString stringWithFormat:OrbitText(@"%lu accounts"), (unsigned long)entry.offers.size()]];
    } else {
        [parts addObject:availability(entry.offers.begin()->second)];
    }
    item.subtitle = [parts componentsJoinedByString:@"  ·  "];
    return item;
}

- (void)presentLibrary {
    NSMutableArray<OrbitItem *> *items = [NSMutableArray new];
    NSString *query = _mode == OrbitBigPicture ? @"" : (_search.text ?: @"");
    auto search = gnx::search_key(utf8(query));
    for (const auto& pair : _entries) {
        NSString *identifier = text(pair.first);
        if (_showFavorites && ![_favorites containsObject:identifier]) continue;
        if (query.length && (search.empty() || !gnx::matches_query(pair.second.display, search)) &&
            [gameName(pair.second.display) rangeOfString:query
                options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location == NSNotFound) continue;
        [items addObject:[self item:identifier entry:pair.second]];
    }
    [items sortUsingComparator:^NSComparisonResult(OrbitItem *left, OrbitItem *right) {
        const auto& a = _entries.at(utf8(left.identifier));
        const auto& b = _entries.at(utf8(right.identifier));
        NSComparisonResult order = NSOrderedSame;
        if (_sort == ReleaseNewest || _sort == ReleaseOldest) {
            const auto& first = a.display.release_date;
            const auto& second = b.display.release_date;
            if (first.empty() != second.empty()) return first.empty() ? NSOrderedDescending : NSOrderedAscending;
            if (first != second) return (first < second) == (_sort == ReleaseOldest) ? NSOrderedAscending : NSOrderedDescending;
        } else if (_sort == RecentlyPlayed) {
            NSDate *first = [self lastPlayed:left.identifier entry:a], *second = [self lastPlayed:right.identifier entry:b];
            if (!!first != !!second) return first ? NSOrderedAscending : NSOrderedDescending;
            if (first) order = [second compare:first];
        } else if (_sort == FavoritesFirst && left.favorite != right.favorite) {
            return left.favorite ? NSOrderedAscending : NSOrderedDescending;
        }
        if (order == NSOrderedSame) order = [left.title localizedCaseInsensitiveCompare:right.title];
        if (_sort == NameDescending) order = (NSComparisonResult)-order;
        if (order == NSOrderedSame) order = [left.identifier compare:right.identifier];
        return order;
    }];
    [_library updateMode:_mode items:items];
    [_favoritesButton setTitle:(_showFavorites ? OrbitText(@"★ Favorites") : OrbitText(@"☆ Favorites")) forState:UIControlStateNormal];
    _favoritesButton.accessibilityLabel = _showFavorites ? OrbitText(@"Show all games") : OrbitText(@"Show favorite games");
    if (!_signingIn) {
        if (items.count) {
            _status.text = [NSString stringWithFormat:@"%lu %@%@", (unsigned long)items.count,
                _showFavorites ? (items.count == 1 ? OrbitText(@"favorite") : OrbitText(@"favorites")) :
                    (items.count == 1 ? OrbitText(@"cloud game") : OrbitText(@"cloud games")), _failedAccounts ? [NSString stringWithFormat:@"  ·  %@", OrbitText(@"Some accounts unavailable")] : @""];
        } else if (!_entries.empty()) {
            _status.text = _showFavorites ? OrbitText(@"No favorites match this view.") : OrbitText(@"No matching games.");
        } else if (_failedAccounts) {
            _status.text = _accountIssue ?: OrbitText(@"Some libraries could not load. Check Accounts or reload.");
        } else if (!_catalogs.empty()) {
            _status.text = OrbitText(@"No playable games in the visible libraries.");
        } else {
            _status.text = OrbitText(@"Sign in with Microsoft to open your cloud library.");
        }
    }
    [self.view setNeedsLayout];
}

- (void)searchBar:(UISearchBar *)search textDidChange:(NSString *)value { [self presentLibrary]; }

- (void)toggleFavoriteFilter {
    _showFavorites = !_showFavorites;
    [prefs() setBool:_showFavorites forKey:ShowFavoritesKey];
    [self presentLibrary];
}

- (void)toggleFavorite:(NSString *)identifier {
    if ([_favorites containsObject:identifier]) [_favorites removeObject:identifier];
    else [_favorites addObject:identifier];
    [prefs() setObject:_favorites.allObjects forKey:FavoritesKey];
    [self presentLibrary];
}

- (void)choose:(NSString *)title values:(NSArray<NSString *> *)values checked:(NSInteger)choice
        select:(void (^)(NSUInteger index))select {
    OrbitPresentMenu(self.navigationController.topViewController, OrbitText(title), nil, values,
        (NSUInteger)choice, NO, select);
}

- (void)showViews {
    if (_signingIn) return;
    [_search resignFirstResponder];
    [self choose:OrbitText(@"Library view") values:@[OrbitText(@"List"), OrbitText(@"Tiles"), OrbitText(@"Spotlight"), OrbitText(@"Big Picture")] checked:_mode select:^(NSUInteger index) {
        _mode = (OrbitViewMode)index;
        [self applyChrome];
        [prefs() setInteger:index forKey:ViewKey];
        [self presentLibrary];
    }];
}

- (void)showSort {
    if (_signingIn) return;
    [_search resignFirstResponder];
    [self choose:OrbitText(@"Sort games") values:@[OrbitText(@"Name A–Z"), OrbitText(@"Name Z–A"), OrbitText(@"Newest release"), OrbitText(@"Oldest release"),
        OrbitText(@"Last played on this iPad"), OrbitText(@"Favorites first")] checked:_sort select:^(NSUInteger index) {
        _sort = (OrbitSort)index;
        [prefs() setInteger:index forKey:SortKey];
        [_library resetSelection];
        [self presentLibrary];
    }];
}

- (void)showOptions {
    if (_signingIn) return;
    [_search resignFirstResponder];
    [self pushOptionsReplacing:NO];
}

- (void)pushOptionsReplacing:(BOOL)replace {
    __weak CloudController *weakSelf = self;
    OrbitOptions *options = [[OrbitOptions alloc] initWithSections:@[OrbitText(@"Library"), OrbitText(@"Play")]
        rows:@[@[_showFavorites ? OrbitText(@"Show all games") : OrbitText(@"Show favorites only"),
                 _directPlay ? OrbitText(@"Open game details before playing") : OrbitText(@"Skip game details"),
                 OrbitText(@"Reload libraries")],
              @[OrbitText(@"Preferences"), OrbitText(@"Preview controls")]]
        select:^(NSIndexPath *path) {
            [weakSelf optionSelected:path];
        }];
    options.title = OrbitText(@"Options");
    if (replace) [self.navigationController setViewControllers:@[self, options] animated:NO];
    else [self.navigationController pushViewController:options animated:YES];
}

- (void)optionSelected:(NSIndexPath *)path {
    if (path.section == 0 && path.row == 0) {
        [self toggleFavoriteFilter];
        [self pushOptionsReplacing:YES];
    } else if (path.section == 0 && path.row == 1) {
        _directPlay = !_directPlay;
        [prefs() setBool:_directPlay forKey:DirectPlayKey];
        [self pushOptionsReplacing:YES];
    } else if (path.section == 0) {
        [self.navigationController popToRootViewControllerAnimated:YES];
        [self refreshSigningIn:nil];
    } else if (path.row == 0) {
        OrbitPreferences *preferences = [OrbitPreferences new];
        [self.navigationController pushViewController:preferences animated:YES];
    } else {
        [self previewControls];
    }
}

- (void)previewControls {
    if (self.navigationController.topViewController.presentedViewController) return;
    CloudPlayer *player = [CloudPlayer new];
    player.modalPresentationStyle = UIModalPresentationFullScreen;
    [self.navigationController.topViewController presentViewController:player animated:YES completion:nil];
}

- (void)showAccounts {
    if (_signingIn) return;
    [_search resignFirstResponder];
    [self pushAccountsReplacing:NO];
}

- (void)pushAccountsReplacing:(BOOL)replace {
    NSArray<NSString *> *keys = [self orderedAccounts:_accounts.allKeys];
    NSMutableArray<NSString *> *rows = [NSMutableArray new];
    for (NSString *slot in keys) {
        NSString *name = [self accountName:slot];
        if ([slot isEqualToString:_defaultAccount]) name = [name stringByAppendingString:[NSString stringWithFormat:@"  ·  %@", OrbitText(@"Default")]];
        if ([_accounts[slot][@"hidden"] boolValue]) name = [name stringByAppendingString:[NSString stringWithFormat:@"  ·  %@", OrbitText(@"Hidden")]];
        [rows addObject:name];
    }
    __weak CloudController *weakSelf = self;
    OrbitOptions *options = [[OrbitOptions alloc] initWithSections:@[OrbitText(@"Saved sign-ins"), @"Microsoft"]
        rows:@[rows, @[OrbitText(@"Add account"), OrbitText(@"Reload libraries")]] select:^(NSIndexPath *path) {
            if (path.section == 0) [weakSelf manageAccount:keys[path.row]];
            else [weakSelf accountMenuAction:path.row];
        }];
    options.title = OrbitText(@"Accounts");
    if (replace) [self.navigationController setViewControllers:@[self, options] animated:NO];
    else [self.navigationController pushViewController:options animated:YES];
}

- (void)accountMenuAction:(NSInteger)row {
    if (_busy || _livePlayer) return;
    [self.navigationController popToRootViewControllerAnimated:YES];
    if (row == 0) [self beginAddAccount];
    else [self refreshSigningIn:nil];
}

- (void)manageAccount:(NSString *)slot {
    if (_busy || _livePlayer) return;
    BOOL hidden = [_accounts[slot][@"hidden"] boolValue];
    [self choose:[self accountName:slot] values:@[OrbitText(@"Use as default"), hidden ? OrbitText(@"Show this library") : OrbitText(@"Hide this library"),
        OrbitText(@"Sign in again"), OrbitText(@"Remove account")] checked:-1 select:^(NSUInteger choice) {
        if (choice == 0) {
            _defaultAccount = slot;
            [self saveAccounts];
            [self pushAccountsReplacing:YES];
        } else if (choice == 1) {
            NSMutableDictionary *record = [_accounts[slot] mutableCopy];
            record[@"hidden"] = @(!hidden);
            _accounts[slot] = record;
            [self saveAccounts];
            [self rebuildEntries];
            if (hidden && !_catalogs.count(utf8(slot))) {
                [self.navigationController popToRootViewControllerAnimated:YES];
                [self refreshSigningIn:nil];
            } else [self pushAccountsReplacing:YES];
        } else if (choice == 2) {
            [self.navigationController popToRootViewControllerAnimated:YES];
            [self beginAddAccount];
        } else {
            [self confirmRemoval:slot];
        }
    }];
}

- (void)confirmRemoval:(NSString *)slot {
    UIViewController *controller = self.navigationController.topViewController;
    UIAlertController *prompt = [UIAlertController alertControllerWithTitle:OrbitText(@"Remove this sign-in?")
        message:OrbitText(@"You can add this Microsoft account again at any time.") preferredStyle:UIAlertControllerStyleAlert];
    prompt.view.tintColor = OrbitColor(OrbitHighlight);
    [prompt addAction:[UIAlertAction actionWithTitle:OrbitText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:OrbitText(@"Remove account") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        if (_busy) return;
        _busy = YES;
        dispatch_async(_worker, ^{
            @autoreleasepool {
                try {
                    gnx::XboxAuth auth(utf8(slot));
                    auth.logout();
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [_accounts removeObjectForKey:slot];
                        if ([_defaultAccount isEqualToString:slot])
                            _defaultAccount = [self orderedAccounts:_accounts.allKeys].firstObject;
                        _catalogs.erase(utf8(slot));
                        [self saveAccounts];
                        [self finishRefresh];
                        [self pushAccountsReplacing:YES];
                    });
                } catch (const std::exception& error) {
                    NSString *message = safeError(error);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self finishRefresh];
                        UIAlertController *alert = [UIAlertController alertControllerWithTitle:OrbitText(@"Account")
                            message:message preferredStyle:UIAlertControllerStyleAlert];
                        alert.view.tintColor = OrbitColor(OrbitHighlight);
                        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [controller presentViewController:alert animated:YES completion:nil];
                    });
                }
            }
        });
    }]];
    [controller presentViewController:prompt animated:YES completion:nil];
}

- (void)openGame:(NSString *)identifier {
    if (_busy || _signingIn || self.navigationController.topViewController != self) return;
    auto found = _entries.find(utf8(identifier));
    if (found == _entries.end()) return;
    [_search resignFirstResponder];
    if (_directPlay && !_livePlayer) { [self chooseAccountFor:identifier]; return; }
    OrbitDetail *detail = [OrbitDetail new];
    detail.controllerNavigation = _mode == OrbitBigPicture;
    if (_livePlayer) detail.playTitle = OrbitText(@"Resume game");
    __weak CloudController *weakSelf = self;
    __weak OrbitDetail *weakDetail = detail;
    detail.play = ^{ [weakSelf chooseAccountFor:identifier]; };
    detail.favorite = ^{
        [weakSelf toggleFavorite:identifier];
        [weakSelf showDetails:weakDetail forGame:identifier loading:NO];
    };
    [self showDetails:detail forGame:identifier loading:YES];
    [self.navigationController pushViewController:detail animated:YES];
    auto game = found->second.display;
    auto locale = [self storeLocale];
    if (!game.description.empty() || game.product_id.empty()) return;
    dispatch_async(_worker, ^{
        @autoreleasepool {
            auto details = game;
            try {
                gnx::Http http;
                std::vector<gnx::Game *> games{&details};
                OrbitFetchStoreMetadata(http, games, locale.first, locale.second, true);
            } catch (const std::exception&) {}
            dispatch_async(dispatch_get_main_queue(), ^{
                auto current = _entries.find(utf8(identifier));
                if (current == _entries.end() || [self storeLocale] != locale) return;
                if (!details.name.empty()) current->second.display = details;
                [self showDetails:weakDetail forGame:identifier loading:NO];
            });
        }
    });
}

- (void)showDetails:(OrbitDetail *)detail forGame:(NSString *)identifier loading:(BOOL)loading {
    auto found = _entries.find(utf8(identifier));
    if (found == _entries.end() || !detail) return;
    const auto& entry = found->second;
    NSString *description = text(entry.display.description);
    if (!description.length) description = loading && !entry.display.product_id.empty() ?
        OrbitText(@"Loading Microsoft Store details…") : OrbitText(@"The Microsoft Store has no description for this listing.");
    [detail showItem:[self item:identifier entry:entry] publisher:text(entry.display.publisher) description:description];
}

- (void)chooseAccountFor:(NSString *)identifier {
    if (_busy) return;
    if (_livePlayer) {
        [self resumeGame];
        return;
    }
    auto found = _entries.find(utf8(identifier));
    if (found == _entries.end()) return;
    NSMutableArray<NSString *> *keys = [NSMutableArray new];
    for (const auto& offer : found->second.offers) [keys addObject:text(offer.first)];
    NSArray<NSString *> *eligible = [self orderedAccounts:keys];
    if (eligible.count == 1) {
        [self play:identifier account:eligible.firstObject];
        return;
    }
    NSMutableArray<NSString *> *labels = [NSMutableArray new];
    for (NSString *slot in eligible) {
        auto offer = found->second.offers.find(utf8(slot));
        [labels addObject:[NSString stringWithFormat:@"%@  ·  %@%@", [self accountName:slot],
            availability(offer->second), [slot isEqualToString:_defaultAccount] ? [NSString stringWithFormat:@"  ·  %@", OrbitText(@"Default")] : @""]];
    }
    __weak CloudController *weakSelf = self;
    OrbitOptions *picker = [[OrbitOptions alloc] initWithSections:@[OrbitText(@"Accounts with access to this title")]
        rows:@[labels] select:^(NSIndexPath *path) {
            [weakSelf play:identifier account:eligible[path.row]];
        }];
    picker.title = OrbitText(@"Play with account");
    [self.navigationController pushViewController:picker animated:YES];
}

- (void)play:(NSString *)identifier account:(NSString *)slot {
    if (_busy || _livePlayer || [_accounts[slot][@"hidden"] boolValue]) return;
    auto found = _entries.find(utf8(identifier));
    if (found == _entries.end()) return;
    auto offer = found->second.offers.find(utf8(slot));
    if (offer == found->second.offers.end()) return;
    UIViewController *controller = self.navigationController.topViewController;
    if (controller.presentedViewController) return;
    try {
        auto auth = std::unique_ptr<gnx::XboxAuth>(new gnx::XboxAuth(utf8(slot)));
        if (!auth->has_saved_login()) throw std::runtime_error("Account sign-in is required. Open Accounts.");
        _streamAuth = std::move(auth);
        CloudPlayer *player = [[CloudPlayer alloc] initWithAuth:*_streamAuth game:offer->second];
        __weak CloudController *weakSelf = self;
        player.didStartPlaying = ^{ [weakSelf recordPlay:identifier account:slot]; };
        player.didBrowseLibrary = ^{ [weakSelf browseDuringGame]; };
        player.didEnd = ^{ [weakSelf gameEnded]; };
        _livePlayer = player;
        player.modalPresentationStyle = UIModalPresentationFullScreen;
        [controller presentViewController:player animated:YES completion:nil];
    } catch (const std::exception& error) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:OrbitText(@"Play") message:safeError(error)
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [controller presentViewController:alert animated:YES completion:nil];
    }
}

- (void)browseDuringGame {
    [self.navigationController popToRootViewControllerAnimated:NO];
    [self applyChrome];
}

- (void)resumeGame {
    if (!_livePlayer.isBrowsing) return;
    UIViewController *controller = self.navigationController.topViewController;
    if (!controller.presentedViewController) {
        [_livePlayer prepareToResume];
        [controller presentViewController:_livePlayer animated:YES completion:nil];
    }
}

- (void)gameEnded {
    _livePlayer = nil;
    _streamAuth.reset();
    [self applyChrome];
}

- (void)recordPlay:(NSString *)identifier account:(NSString *)slot {
    _played[[self historyKey:identifier account:slot]] = [NSDate date];
    [prefs() setObject:_played forKey:PlayedKey];
    [self presentLibrary];
}

- (void)checkConnection {
    if (_busy) return;
    dispatch_async(_worker, ^{
        @autoreleasepool {
            try {
                gnx::Http http;
                auto result = http.get("https://login.microsoftonline.com/consumers/v2.0/.well-known/openid-configuration");
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!_busy) _status.text = result.ok() ? OrbitText(@"Microsoft HTTPS connection verified.") : OrbitText(@"Microsoft returned an error.");
                });
            } catch (const std::exception&) {}
        }
    });
}

@end

@interface OrbitNavigation : UINavigationController
@end
@implementation OrbitNavigation
- (UIViewController *)childViewControllerForStatusBarHidden { return self.topViewController; }
@end

@interface CloudApp : UIResponder<UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation CloudApp {
    CloudController *_controller;
}

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    _controller = [CloudController new];
    UINavigationController *navigation = [[OrbitNavigation alloc] initWithRootViewController:_controller];
    OrbitStyleNavigation(navigation.navigationBar);
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = OrbitColor(OrbitCanvas);
    self.window.rootViewController = navigation;
    [self.window makeKeyAndVisible];
    return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary *)options {
    (void)_controller.view;
    if ([url.host isEqualToString:@"check"]) [_controller checkConnection];
    if ([url.host isEqualToString:@"controls"]) [_controller previewControls];
    return YES;
}

@end

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && std::strcmp(argv[1], "--check-webrtc") == 0) {
            bool ready = XboxCloudCheckWebRTC();
            std::printf("WebRTC offer with DTLS fingerprint, ICE credentials and video: %s\n",
                ready ? "ok" : "failed");
            return ready ? 0 : 1;
        }
        if (argc == 2 && std::strcmp(argv[1], "--check-https") == 0) {
            gnx::Http http;
            bool complete = true;
            for (const char *url : {
                    "https://login.microsoftonline.com/consumers/v2.0/.well-known/openid-configuration",
                    "https://login.live.com/",
                    "https://user.auth.xboxlive.com/",
                    "https://xsts.auth.xboxlive.com/",
                    "https://xgpuweb.gssv-play-prod.xboxlive.com/",
                    "https://displaycatalog.mp.microsoft.com/"}) {
                try {
                    auto reply = http.get(url);
                    std::printf("%s TLS verified, HTTP %ld\n", url, reply.status);
                } catch (const std::exception& error) {
                    std::printf("%s\n", error.what());
                    complete = false;
                }
            }
            return complete ? 0 : 1;
        }
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([CloudApp class]));
    }
}
