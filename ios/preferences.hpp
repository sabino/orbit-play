#pragma once
#import <UIKit/UIKit.h>
#import "controller.hpp"

extern NSString *const OrbitPreferencesChanged;
extern NSString *const OrbitFullscreenPreference;
extern NSString *const OrbitExternalVideoPreference;
extern NSString *const OrbitShowStatsPreference;

NSString *OrbitText(NSString *key);
NSString *OrbitAppLanguage(void);
NSString *OrbitStoreLanguage(void);
BOOL OrbitFullscreen(void);
BOOL OrbitExternalVideo(void);
NSInteger OrbitStreamResolution(void);
int OrbitStreamFPS(void);
int OrbitStreamBitrate(void);
BOOL OrbitShowStats(void);
void OrbitSetShowStats(BOOL show);

@interface OrbitPreferences : OrbitControllerTable<UITableViewDataSource, UITableViewDelegate>
@property(nonatomic, copy) void (^browseLibrary)(void);
@property(nonatomic) BOOL inGame;
@end
