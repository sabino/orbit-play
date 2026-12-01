#import "controller.hpp"

@protocol OrbitMicroProfile
@property(nonatomic, readonly) GCControllerDirectionPad *dpad;
@property(nonatomic, readonly) GCControllerButtonInput *buttonA, *buttonX;
@end

static id<OrbitMicroProfile> microProfile(GCController *controller) {
    return [controller respondsToSelector:NSSelectorFromString(@"microGamepad")]
        ? [controller valueForKey:@"microGamepad"] : nil;
}

GCController *OrbitConnectedPad() {
    GCController *basic = nil;
    for (GCController *controller in [NSClassFromString(@"GCController") controllers]) {
        if (controller.extendedGamepad) return controller;
        if (!basic && (controller.gamepad || microProfile(controller))) basic = controller;
    }
    return basic;
}

static bool optionalButton(GCExtendedGamepad *pad, NSString *name) {
    if (![pad respondsToSelector:NSSelectorFromString(name)]) return false;
    return ((GCControllerButtonInput *)[pad valueForKey:name]).pressed;
}

gnx::xcloud::GamepadFrame OrbitPadFrame(GCController *controller) {
    gnx::xcloud::GamepadFrame state{};
    GCExtendedGamepad *extended = controller.extendedGamepad;
    GCGamepad *basic = extended ? nil : controller.gamepad;
    id<OrbitMicroProfile> micro = extended || basic ? nil : microProfile(controller);
    GCControllerDirectionPad *direction = extended ? extended.dpad : basic ? basic.dpad : micro.dpad;
    state.a = extended ? extended.buttonA.pressed : basic ? basic.buttonA.pressed : micro.buttonA.pressed;
    state.b = extended ? extended.buttonB.pressed : basic.buttonB.pressed;
    state.x = extended ? extended.buttonX.pressed : basic ? basic.buttonX.pressed : micro.buttonX.pressed;
    state.y = extended ? extended.buttonY.pressed : basic.buttonY.pressed;
    state.dpad_left = direction.left.pressed;
    state.dpad_right = direction.right.pressed;
    state.dpad_up = direction.up.pressed;
    state.dpad_down = direction.down.pressed;
    state.left_shoulder = extended ? extended.leftShoulder.pressed : basic.leftShoulder.pressed;
    state.right_shoulder = extended ? extended.rightShoulder.pressed : basic.rightShoulder.pressed;
    if (extended) {
        state.left_x = extended.leftThumbstick.xAxis.value;
        state.left_y = extended.leftThumbstick.yAxis.value;
        state.right_x = extended.rightThumbstick.xAxis.value;
        state.right_y = extended.rightThumbstick.yAxis.value;
        state.left_trigger = extended.leftTrigger.value;
        state.right_trigger = extended.rightTrigger.value;
        state.left_thumb = optionalButton(extended, @"leftThumbstickButton");
        state.right_thumb = optionalButton(extended, @"rightThumbstickButton");
        state.menu = optionalButton(extended, @"buttonMenu");
        state.view = optionalButton(extended, @"buttonOptions");
        state.nexus = optionalButton(extended, @"buttonHome");
    }
    return state;
}

unsigned OrbitPadKeys::pressed() {
    GCController *controller = OrbitConnectedPad();
    auto pad = OrbitPadFrame(controller);
    unsigned held = 0;
    if (pad.dpad_left || pad.left_x < -.6f) held |= OrbitPadLeft;
    if (pad.dpad_right || pad.left_x > .6f) held |= OrbitPadRight;
    if (pad.dpad_up || pad.left_y > .6f) held |= OrbitPadUp;
    if (pad.dpad_down || pad.left_y < -.6f) held |= OrbitPadDown;
    if (pad.a) held |= OrbitPadAccept;
    if (pad.b || (pad.x && !controller.gamepad && !controller.extendedGamepad))
        held |= OrbitPadBack;
    if (pad.y) held |= OrbitPadFavorite;
    unsigned result = held & ~previous;
    previous = held;
    return result;
}

@implementation OrbitControllerTable {
    NSTimer *_inputTimer;
    OrbitPadKeys _keys;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_inputTimer invalidate];
    _keys = {};
    _inputTimer = [NSTimer scheduledTimerWithTimeInterval:.10 target:self
        selector:@selector(readTablePad:) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_inputTimer invalidate];
    _inputTimer = nil;
}

- (void)readTablePad:(NSTimer *)timer {
    unsigned keys = _keys.pressed();
    if (!keys || self.presentedViewController || self.navigationController.presentedViewController ||
        self.navigationController.topViewController != self) return;
    UINavigationController *nav = self.navigationController;
    if (keys & OrbitPadBack) {
        if (nav.viewControllers.count > 1) [nav popViewControllerAnimated:YES];
        else [self dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    UITableView *table = (UITableView *)self.view;
    NSIndexPath *selection = table.indexPathForSelectedRow;
    if ((keys & OrbitPadAccept) && selection) {
        if ([table.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
            [table.delegate tableView:table didSelectRowAtIndexPath:selection];
        return;
    }
    if (!(keys & (OrbitPadUp | OrbitPadDown | OrbitPadAccept))) return;
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray new];
    for (NSInteger section = 0; section < table.numberOfSections; ++section) {
        for (NSInteger row = 0; row < [table numberOfRowsInSection:section]; ++row)
            [rows addObject:[NSIndexPath indexPathForRow:row inSection:section]];
    }
    if (!rows.count) return;
    NSUInteger index = selection ? [rows indexOfObject:selection] : NSNotFound;
    if (index == NSNotFound) index = 0;
    else if ((keys & OrbitPadDown) && index + 1 < rows.count) ++index;
    else if ((keys & OrbitPadUp) && index > 0) --index;
    [table selectRowAtIndexPath:rows[index] animated:NO scrollPosition:UITableViewScrollPositionNone];
    [table scrollToRowAtIndexPath:rows[index] atScrollPosition:UITableViewScrollPositionNone animated:YES];
}
@end
