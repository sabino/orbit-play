#import "library.hpp"
#import "theme.hpp"
#import "cache.hpp"
#import "preferences.hpp"
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>

@implementation OrbitItem
@end

static UILabel *label(CGFloat size, UIColor *color, BOOL bold = NO) {
    UILabel *view = [UILabel new];
    view.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    view.textColor = color;
    return view;
}

static UIButton *actionButton(NSString *title) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tintColor = OrbitColor(OrbitHighlight);
    button.backgroundColor = OrbitColor(OrbitRaised);
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.layer.cornerRadius = 8;
    [button setTitle:title forState:UIControlStateNormal];
    return button;
}

@interface OrbitArtwork : UIImageView
@property(nonatomic) BOOL animatesArtwork;
- (void)loadURL:(NSString *)address;
@end

@implementation OrbitArtwork {
    NSURLSessionDataTask *_task;
    NSString *_address;
    NSUInteger _loadID;
}

static UIImage *decodeArtwork(NSData *data) {
    if (!data.length || data.length > 2 * 1024 * 1024) return nil;
    UIImage *image = [UIImage imageWithData:data];
    return image.size.width > 1400 || image.size.height > 1400 ? nil : image;
}

- (void)loadURL:(NSString *)address {
    if ([_address isEqualToString:address]) return;
    [_task cancel];
    _task = nil;
    NSUInteger loadID = ++_loadID;
    _address = [address copy];
    if (!self.animatesArtwork || !address.length) self.image = nil;
    NSURL *url = [NSURL URLWithString:address ?: @""];
    if (![url.scheme isEqualToString:@"https"] || !url.host.length) return;
    static NSCache *cache;
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSClassFromString(@"NSCache") new];
        cache.totalCostLimit = 12 * 1024 * 1024;
        cache.countLimit = 48;
        NSURLSessionConfiguration *config = [NSClassFromString(@"NSURLSessionConfiguration") ephemeralSessionConfiguration];
        config.HTTPMaximumConnectionsPerHost = 3;
        config.timeoutIntervalForResource = 12;
        session = [NSClassFromString(@"NSURLSession") sessionWithConfiguration:config];
    });
    UIImage *cached = [cache objectForKey:address];
    if (cached) {
        [self showImage:cached];
        return;
    }
    __weak OrbitArtwork *weakSelf = self;
    void (^display)(UIImage *) = ^(UIImage *image) {
        if (!image) return;
        [cache setObject:image forKey:address cost:(NSUInteger)(image.size.width * image.size.height * 4)];
        dispatch_async(dispatch_get_main_queue(), ^{
            OrbitArtwork *artwork = weakSelf;
            if (artwork && artwork->_loadID == loadID) {
                [artwork showImage:image];
            }
        });
    };
    OrbitReadArtwork(address, ^(NSData *data) {
        UIImage *image = decodeArtwork(data);
        if (image) { display(image); return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            OrbitArtwork *artwork = weakSelf;
            if (!artwork || artwork->_loadID != loadID) return;
            artwork->_task = [session dataTaskWithURL:url completionHandler:^(NSData *downloaded, NSURLResponse *response, NSError *error) {
                if (error) return;
                UIImage *decoded = decodeArtwork(downloaded);
                if (!decoded) return;
                OrbitSaveArtwork(address, downloaded);
                display(decoded);
            }];
            [artwork->_task resume];
        });
    });
}

- (void)showImage:(UIImage *)image {
    if (self.animatesArtwork && self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView transitionWithView:self duration:.20 options:UIViewAnimationOptionTransitionCrossDissolve
            animations:^{ self.image = image; } completion:nil];
    } else self.image = image;
}

- (void)dealloc { [_task cancel]; }
@end

@interface OrbitCard : UICollectionViewCell
@property(nonatomic) OrbitViewMode mode;
@property(nonatomic, strong) OrbitArtwork *art;
@property(nonatomic, strong) UILabel *title, *subtitle;
@property(nonatomic, strong) UIButton *star;
@property(nonatomic, copy) void (^toggleFavorite)(void);
@end

@implementation OrbitCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.contentView.backgroundColor = OrbitColor(OrbitSurface);
    self.contentView.clipsToBounds = YES;
    self.contentView.layer.cornerRadius = 10;
    _art = [OrbitArtwork new];
    _art.backgroundColor = OrbitColor(OrbitCanvas);
    _art.contentMode = UIViewContentModeScaleAspectFill;
    _art.clipsToBounds = YES;
    [self.contentView addSubview:_art];
    _title = label(16, OrbitColor(OrbitForeground), YES);
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = .78;
    [self.contentView addSubview:_title];
    _subtitle = label(12, OrbitColor(OrbitSecondary));
    [self.contentView addSubview:_subtitle];
    _star = actionButton(@"☆");
    _star.titleLabel.font = [UIFont systemFontOfSize:23];
    [_star addTarget:self action:@selector(favoritePressed) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:_star];
    return self;
}
- (void)favoritePressed { if (_toggleFavorite) _toggleFavorite(); }
- (void)prepareForReuse {
    [super prepareForReuse];
    [_art loadURL:nil];
    _toggleFavorite = nil;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    if (_mode == OrbitList) {
        _art.frame = CGRectMake(0, 0, 60, h);
        _title.frame = CGRectMake(76, 10, w - 140, 23);
        _subtitle.frame = CGRectMake(76, 34, w - 140, 22);
    } else {
        CGFloat imageHeight = h - 57;
        _art.frame = CGRectMake(0, 0, w, imageHeight);
        _title.frame = CGRectMake(10, imageHeight + 5, w - 20, 23);
        _subtitle.frame = CGRectMake(10, imageHeight + 28, w - 20, 21);
    }
    _star.frame = CGRectMake(w - 45, 5, 40, 40);
}
@end

@interface OrbitLibrary ()<UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@end

@implementation OrbitLibrary {
    UICollectionView *_collection;
    UICollectionViewFlowLayout *_flow;
    OrbitArtwork *_hero;
    UILabel *_heroTitle, *_heroCaption;
    UIButton *_open, *_star;
    UIView *_feature, *_featurePanel;
    NSString *_selected;
    CGSize _lastSize;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _items = @[];
    _flow = [NSClassFromString(@"UICollectionViewFlowLayout") new];
    _flow.minimumInteritemSpacing = 12;
    _flow.minimumLineSpacing = 12;
    _collection = [[UICollectionView alloc] initWithFrame:CGRectMake(0,0,0,0) collectionViewLayout:_flow];
    [_collection registerClass:[OrbitCard class] forCellWithReuseIdentifier:@"cover"];
    _collection.dataSource = self;
    _collection.delegate = self;
    _collection.backgroundColor = OrbitColor(OrbitCanvas);
    _collection.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self addSubview:_collection];

    _feature = [UIView new];
    _feature.backgroundColor = OrbitColor(OrbitSurface);
    _feature.layer.cornerRadius = 14;
    _feature.clipsToBounds = YES;
    [self addSubview:_feature];
    _hero = [OrbitArtwork new];
    _hero.animatesArtwork = YES;
    _hero.contentMode = UIViewContentModeScaleAspectFill;
    _hero.clipsToBounds = YES;
    [_feature addSubview:_hero];
    _featurePanel = [UIView new];
    _featurePanel.backgroundColor = OrbitColor(OrbitSurface);
    [_feature addSubview:_featurePanel];
    _heroTitle = label(34, OrbitColor(OrbitForeground), YES);
    _heroTitle.numberOfLines = 3;
    _heroTitle.adjustsFontSizeToFitWidth = YES;
    _heroTitle.minimumScaleFactor = .65;
    [_featurePanel addSubview:_heroTitle];
    _heroCaption = label(15, OrbitColor(OrbitSecondary));
    _heroCaption.numberOfLines = 2;
    [_featurePanel addSubview:_heroCaption];
    _open = actionButton(OrbitText(@"Open game"));
    _open.backgroundColor = OrbitColor(OrbitAction);
    _open.tintColor = OrbitColor(OrbitOnAction);
    [_open addTarget:self action:@selector(openSelection) forControlEvents:UIControlEventTouchUpInside];
    [_featurePanel addSubview:_open];
    _star = actionButton(@"☆");
    _star.titleLabel.font = [UIFont systemFontOfSize:24];
    [_star addTarget:self action:@selector(markSelection) forControlEvents:UIControlEventTouchUpInside];
    [_featurePanel addSubview:_star];
    return self;
}

- (BOOL)hasFeature { return (_mode == OrbitSpotlight || _mode == OrbitBigPicture) && _items.count; }

- (NSInteger)selection {
    for (NSInteger i = 0; i < (NSInteger)_items.count; ++i)
        if ([_items[i].identifier isEqualToString:_selected]) return i;
    return _items.count ? 0 : NSNotFound;
}

- (void)updateMode:(OrbitViewMode)mode items:(NSArray<OrbitItem *> *)items {
    const BOOL changing = _mode != mode;
    if (changing && _mode < OrbitSpotlight) _selected = nil;
    _mode = mode;
    _flow.scrollDirection = mode >= OrbitSpotlight ? UICollectionViewScrollDirectionHorizontal :
        UICollectionViewScrollDirectionVertical;
    [self refreshItems:items];
    if (changing) [_collection setContentOffset:CGPointMake(0,0) animated:NO];
    [self setNeedsLayout];
}

- (void)applyTheme {
    self.backgroundColor = OrbitColor(OrbitCanvas);
    _collection.backgroundColor = OrbitColor(OrbitCanvas);
    _feature.backgroundColor = OrbitColor(OrbitSurface);
    _featurePanel.backgroundColor = OrbitColor(OrbitSurface);
    _hero.backgroundColor = OrbitColor(OrbitField);
    _heroTitle.textColor = OrbitColor(OrbitForeground);
    _heroCaption.textColor = OrbitColor(OrbitSecondary);
    _star.backgroundColor = OrbitColor(OrbitRaised);
    _star.tintColor = OrbitColor(OrbitHighlight);
    _open.backgroundColor = OrbitColor(OrbitAction);
    _open.tintColor = OrbitColor(OrbitOnAction);
    [_collection reloadData];
}

- (void)refreshItems:(NSArray<OrbitItem *> *)items {
    _items = [items copy];
    [self updateFeature];
    [_collection reloadData];
    [self setNeedsLayout];
}

- (void)resetSelection {
    _selected = nil;
    [_collection setContentOffset:CGPointMake(0,0) animated:NO];
}

- (void)updateFeature {
    _feature.hidden = ![self hasFeature];
    if (_feature.hidden) { [_hero loadURL:nil]; return; }
    NSInteger index = [self selection];
    _selected = _items[index].identifier;
    OrbitItem *item = _items[index];
    BOOL titleChanged = ![_heroTitle.text isEqualToString:item.title];
    _heroTitle.text = item.title;
    _heroCaption.text = item.subtitle;
    [_hero loadURL:item.heroURL.length ? item.heroURL : item.coverURL];
    [_star setTitle:(item.favorite ? @"★" : @"☆") forState:UIControlStateNormal];
    _star.tintColor = OrbitColor(OrbitHighlight);
    _open.backgroundColor = OrbitColor(OrbitAction);
    [_open setTitle:OrbitText(@"Open game") forState:UIControlStateNormal];
    if (_mode == OrbitBigPicture && titleChanged && self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        _heroTitle.alpha = _heroCaption.alpha = .3;
        _heroTitle.transform = (CGAffineTransform{1, 0, 0, 1, 12, 0});
        [UIView animateWithDuration:.23 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
            animations:^{
                _heroTitle.alpha = _heroCaption.alpha = 1;
                _heroTitle.transform = (CGAffineTransform{1, 0, 0, 1, 0, 0});
            } completion:nil];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat featureHeight = [self hasFeature] ? std::floor(h * (_mode == OrbitBigPicture ? .52 : .56)) : 0;
    _feature.frame = CGRectMake(0, 0, w, featureHeight);
    const CGFloat panel = _mode == OrbitBigPicture ? std::min<CGFloat>(340, w * .35) : std::min<CGFloat>(360, w * .41);
    _hero.frame = CGRectMake(panel, 0, w - panel, featureHeight);
    _featurePanel.frame = CGRectMake(0, 0, panel, featureHeight);
    _heroTitle.frame = CGRectMake(22, 12, panel - 44, std::max<CGFloat>(0, featureHeight - 120));
    _heroCaption.frame = CGRectMake(22, featureHeight - 108, panel - 44, 42);
    _open.frame = CGRectMake(22, featureHeight - 58, 144, 42);
    _star.frame = CGRectMake(174, featureHeight - 58, 46, 42);
    const CGFloat top = featureHeight ? featureHeight + 12 : 0;
    _collection.frame = CGRectMake(0, top, w, std::max<CGFloat>(0, h - top));
    if (_lastSize.width != w || _lastSize.height != h - top) {
        _lastSize = _collection.bounds.size;
        [_flow invalidateLayout];
    }
}

- (NSInteger)collectionView:(UICollectionView *)view numberOfItemsInSection:(NSInteger)section { return _items.count; }

- (CGSize)collectionView:(UICollectionView *)view layout:(UICollectionViewLayout *)layout
    sizeForItemAtIndexPath:(NSIndexPath *)path {
    CGFloat w = view.bounds.size.width;
    if (_mode == OrbitList) return CGSizeMake(std::max<CGFloat>(1, w), 66);
    if (_mode == OrbitTiles) {
        CGFloat count = w >= 800 ? 6 : 4;
        CGFloat card = std::max<CGFloat>(1, std::floor((w - 12 * (count - 1)) / count));
        return CGSizeMake(card, std::floor(card * 1.26) + 57);
    }
    CGFloat card = _mode == OrbitBigPicture ? 185 : 136;
    return CGSizeMake(card, std::max<CGFloat>(1, view.bounds.size.height - 12));
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)view cellForItemAtIndexPath:(NSIndexPath *)path {
    OrbitCard *card = [view dequeueReusableCellWithReuseIdentifier:@"cover" forIndexPath:path];
    OrbitItem *item = _items[path.item];
    card.mode = _mode;
    card.contentView.backgroundColor = OrbitColor(OrbitSurface);
    card.art.backgroundColor = OrbitColor(OrbitField);
    card.star.backgroundColor = OrbitColor(OrbitRaised);
    card.title.textColor = OrbitColor(OrbitForeground);
    card.subtitle.textColor = OrbitColor(OrbitSecondary);
    card.title.text = item.title;
    card.subtitle.text = item.subtitle;
    [card.art loadURL:item.coverURL];
    [card.star setTitle:(item.favorite ? @"★" : @"☆") forState:UIControlStateNormal];
    NSString *identifier = item.identifier;
    __weak OrbitLibrary *weakSelf = self;
    card.toggleFavorite = ^{
        OrbitLibrary *library = weakSelf;
        if (library.favoriteItem) library.favoriteItem(identifier);
    };
    BOOL focused = [self hasFeature] && [identifier isEqualToString:_selected];
    card.layer.borderWidth = focused ? (_mode == OrbitBigPicture ? 3 : 2) : 0;
    card.star.tintColor = OrbitColor(OrbitHighlight);
    card.layer.borderColor = OrbitColor(OrbitHighlight).CGColor;
    card.layer.cornerRadius = 10;
    [card setNeedsLayout];
    return card;
}

- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)path {
    if ([self hasFeature]) {
        _selected = _items[path.item].identifier;
        [self updateFeature];
        [view reloadData];
    } else if (_openItem) {
        _openItem(_items[path.item].identifier);
    }
}

- (void)openSelection { if (_selected && _openItem) _openItem(_selected); }
- (void)markSelection { if (_selected && _favoriteItem) _favoriteItem(_selected); }

- (void)handlePadKeys:(unsigned)keys {
    if (_mode != OrbitBigPicture || !self.window || !_items.count) return;
    if (keys & (OrbitPadLeft | OrbitPadRight)) {
        NSInteger index = std::clamp([self selection] + ((keys & OrbitPadLeft) ? -1 : 1),
            (NSInteger)0, (NSInteger)_items.count - 1);
        _selected = _items[index].identifier;
        [self updateFeature];
        [_collection reloadData];
        Class indexPath = NSClassFromString(@"NSIndexPath");
        [_collection scrollToItemAtIndexPath:[indexPath indexPathForItem:index inSection:0]
            atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally animated:YES];
    }
    if (keys & OrbitPadAccept) [self openSelection];
    if (keys & OrbitPadFavorite) [self markSelection];
}

@end

@implementation OrbitOptions {
    NSArray<NSString *> *_names;
    NSArray<NSArray<NSString *> *> *_rows;
    void (^_select)(NSIndexPath *);
}

- (instancetype)initWithSections:(NSArray<NSString *> *)names rows:(NSArray<NSArray<NSString *> *> *)rows
                          select:(void (^)(NSIndexPath *path))select {
    self = [super init];
    if (self) { _names = [names copy]; _rows = [rows copy]; _select = [select copy]; }
    return self;
}
- (void)loadView {
    UITableView *table = [[UITableView alloc] initWithFrame:CGRectMake(0,0,0,0) style:UITableViewStyleGrouped];
    table.backgroundColor = OrbitColor(OrbitCanvas);
    table.separatorColor = OrbitColor(OrbitDivider);
    table.dataSource = self;
    table.delegate = self;
    self.view = table;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    UITableView *table = (UITableView *)self.view;
    table.backgroundColor = OrbitColor(OrbitCanvas);
    table.separatorColor = OrbitColor(OrbitDivider);
    table.tintColor = OrbitColor(OrbitHighlight);
    [table reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)view { return _rows.count; }
- (NSInteger)tableView:(UITableView *)view numberOfRowsInSection:(NSInteger)section { return _rows[section].count; }
- (UIView *)tableView:(UITableView *)view viewForHeaderInSection:(NSInteger)section {
    UILabel *heading = label(15, OrbitColor(OrbitSecondary), YES);
    heading.text = [@"   " stringByAppendingString:_names[section]];
    return heading;
}
- (CGFloat)tableView:(UITableView *)view heightForHeaderInSection:(NSInteger)section { return 36; }
- (UITableViewCell *)tableView:(UITableView *)view cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [view dequeueReusableCellWithIdentifier:@"option"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"option"];
    OrbitStyleCell(cell);
    cell.textLabel.text = _rows[path.section][path.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)view didSelectRowAtIndexPath:(NSIndexPath *)path {
    [view deselectRowAtIndexPath:path animated:YES];
    if (_select) _select(path);
}
@end

@implementation OrbitDetail {
    OrbitArtwork *_art;
    UILabel *_heading, *_metadata, *_description;
    UIScrollView *_body;
    UIButton *_playButton, *_favoriteButton;
    NSTimer *_controllerTimer;
    OrbitPadKeys _padKeys;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = OrbitText(@"Game details");
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    _art = [OrbitArtwork new];
    _art.backgroundColor = OrbitColor(OrbitSurface);
    _art.contentMode = UIViewContentModeScaleAspectFill;
    _art.clipsToBounds = YES;
    _art.layer.cornerRadius = 12;
    [self.view addSubview:_art];
    _body = [UIScrollView new];
    [self.view addSubview:_body];
    _heading = label(34, OrbitColor(OrbitForeground), YES);
    _heading.numberOfLines = 0;
    _metadata = label(15, OrbitColor(OrbitHighlight));
    _metadata.numberOfLines = 0;
    _description = label(18, OrbitColor(OrbitSecondary));
    _description.numberOfLines = 0;
    for (UIView *view in @[_heading, _metadata, _description]) [_body addSubview:view];
    _playButton = actionButton(OrbitText(@"Play"));
    _playButton.backgroundColor = OrbitColor(OrbitAction);
    _playButton.tintColor = OrbitColor(OrbitOnAction);
    [_playButton addTarget:self action:@selector(playPressed) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_playButton];
    _favoriteButton = actionButton(OrbitText(@"Favorite"));
    [_favoriteButton addTarget:self action:@selector(favoritePressed) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_favoriteButton];
}
- (void)showItem:(OrbitItem *)item publisher:(NSString *)publisher description:(NSString *)description {
    (void)self.view;
    _heading.text = item.title;
    self.title = OrbitText(@"Game details");
    [_playButton setTitle:self.playTitle ?: OrbitText(@"Play") forState:UIControlStateNormal];
    _playButton.backgroundColor = OrbitColor(OrbitAction);
    _favoriteButton.tintColor = OrbitColor(OrbitHighlight);
    _metadata.textColor = OrbitColor(OrbitHighlight);
    _metadata.text = publisher.length ? [NSString stringWithFormat:@"%@  ·  %@", publisher, item.subtitle] : item.subtitle;
    _description.text = description;
    [_art loadURL:item.coverURL];
    [_favoriteButton setTitle:(item.favorite ? OrbitText(@"★  Favorited") : OrbitText(@"☆  Favorite")) forState:UIControlStateNormal];
    [self.view setNeedsLayout];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    _art.backgroundColor = OrbitColor(OrbitField);
    _heading.textColor = OrbitColor(OrbitForeground);
    _description.textColor = OrbitColor(OrbitSecondary);
    _metadata.textColor = OrbitColor(OrbitHighlight);
    _playButton.backgroundColor = OrbitColor(OrbitAction);
    _playButton.tintColor = OrbitColor(OrbitOnAction);
    _favoriteButton.backgroundColor = OrbitColor(OrbitRaised);
    _favoriteButton.tintColor = OrbitColor(OrbitHighlight);
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.topLayoutGuide.length + 22;
    CGFloat coverWidth = std::min<CGFloat>(240, w * .24), x = coverWidth + 64;
    _art.frame = CGRectMake(24, top, coverWidth, coverWidth * 1.5);
    CGFloat bodyWidth = std::max<CGFloat>(1, w - x - 26);
    _body.frame = CGRectMake(x, top, bodyWidth, std::max<CGFloat>(1, h-top-82));
    CGFloat y = 0;
    for (UILabel *view in @[_heading, _metadata, _description]) {
        CGFloat height = [view sizeThatFits:CGSizeMake(bodyWidth, 10000)].height;
        view.frame = CGRectMake(0, y, bodyWidth, height);
        y += height + 17;
    }
    _body.contentSize = CGSizeMake(bodyWidth, y);
    _playButton.frame = CGRectMake(x, h - 64, 156, 44);
    _favoriteButton.frame = CGRectMake(x + 166, h - 64, 156, 44);
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_controllerNavigation) return;
    _padKeys = {};
    _controllerTimer = [NSTimer scheduledTimerWithTimeInterval:.10 target:self
        selector:@selector(readController:) userInfo:nil repeats:YES];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_controllerTimer invalidate];
    _controllerTimer = nil;
}
- (void)readController:(NSTimer *)timer {
    unsigned keys = _padKeys.pressed();
    if (self.presentedViewController || self.navigationController.presentedViewController) return;
    if (keys & OrbitPadBack) [self.navigationController popViewControllerAnimated:YES];
    else if (keys & OrbitPadAccept) [self playPressed];
    else if (keys & OrbitPadFavorite) [self favoritePressed];
    else if (keys & (OrbitPadUp | OrbitPadDown)) {
        CGFloat limit = std::max<CGFloat>(0, _body.contentSize.height - _body.bounds.size.height);
        CGFloat delta = (keys & OrbitPadDown) ? 110 : -110;
        [_body setContentOffset:CGPointMake(0, std::clamp(_body.contentOffset.y + delta, (CGFloat)0, limit))
                       animated:YES];
    }
}
- (void)playPressed { if (_play) _play(); }
- (void)favoritePressed { if (_favorite) _favorite(); }
@end
