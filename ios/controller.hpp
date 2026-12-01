#pragma once
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

#include "../src/core/xcloud_protocol.hpp"

GCController *OrbitConnectedPad(void);
gnx::xcloud::GamepadFrame OrbitPadFrame(GCController *controller);

enum OrbitPadKey : unsigned {
    OrbitPadLeft = 1, OrbitPadRight = 2, OrbitPadUp = 4, OrbitPadDown = 8,
    OrbitPadAccept = 16, OrbitPadBack = 32, OrbitPadFavorite = 64
};

struct OrbitPadKeys {
    unsigned previous = ~0u;
    unsigned pressed();
};

@interface OrbitControllerTable : UIViewController
@end
