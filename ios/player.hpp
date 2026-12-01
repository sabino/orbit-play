#pragma once

#import <UIKit/UIKit.h>

#include "../src/core/auth.hpp"
#include "../src/core/catalog.hpp"

extern NSString *const OrbitControlsPreference;
NSArray<NSString *> *OrbitControlModes(void);

@interface CloudPlayer : UIViewController
@property(nonatomic, copy) void (^didStartPlaying)(void);
@property(nonatomic, copy) void (^didBrowseLibrary)(void);
@property(nonatomic, copy) void (^didEnd)(void);
- (BOOL)isBrowsing;
- (void)prepareToResume;
- (instancetype)initWithAuth:(gnx::XboxAuth&)auth game:(const gnx::Game&)game;
@end
