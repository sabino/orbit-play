#pragma once
#import <UIKit/UIKit.h>
#import "controller.hpp"

typedef NS_ENUM(NSInteger, OrbitViewMode) { OrbitList, OrbitTiles, OrbitSpotlight, OrbitBigPicture };

@interface OrbitItem : NSObject
@property(nonatomic, copy) NSString *identifier, *title, *subtitle, *coverURL, *heroURL;
@property(nonatomic) BOOL favorite;
@end

@interface OrbitLibrary : UIView
@property(nonatomic) OrbitViewMode mode;
@property(nonatomic, copy) NSArray<OrbitItem *> *items;
@property(nonatomic, copy) void (^openItem)(NSString *identifier);
@property(nonatomic, copy) void (^favoriteItem)(NSString *identifier);
- (void)updateMode:(OrbitViewMode)mode items:(NSArray<OrbitItem *> *)items;
- (void)applyTheme;
- (void)refreshItems:(NSArray<OrbitItem *> *)items;
- (void)resetSelection;
- (void)handlePadKeys:(unsigned)keys;
@end

@interface OrbitOptions : OrbitControllerTable<UITableViewDataSource, UITableViewDelegate>
- (instancetype)initWithSections:(NSArray<NSString *> *)names
                            rows:(NSArray<NSArray<NSString *> *> *)rows
                          select:(void (^)(NSIndexPath *path))select;
@end

@interface OrbitDetail : UIViewController
@property(nonatomic) BOOL controllerNavigation;
@property(nonatomic, copy) NSString *playTitle;
@property(nonatomic, copy) void (^play)(void);
@property(nonatomic, copy) void (^favorite)(void);
- (void)showItem:(OrbitItem *)item publisher:(NSString *)publisher description:(NSString *)description;
@end
