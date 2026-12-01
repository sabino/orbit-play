#pragma once
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSUInteger, OrbitTone) {
    OrbitCanvas, OrbitSurface, OrbitRaised, OrbitField, OrbitDivider,
    OrbitForeground, OrbitSecondary, OrbitHighlight, OrbitOnAction, OrbitAction
};

extern NSString *const OrbitThemePreference;
NSUInteger OrbitThemeIndex(void);
UIColor *OrbitColor(OrbitTone tone);
void OrbitStyleNavigation(UINavigationBar *bar);
void OrbitStyleCell(UITableViewCell *cell);
void OrbitStyleSearch(UISearchBar *search);

void OrbitPresentMenu(UIViewController *presenter, NSString *title, NSString *message,
                      NSArray<NSString *> *labels, NSUInteger checked, BOOL themePreviews,
                      void (^select)(NSUInteger index));
