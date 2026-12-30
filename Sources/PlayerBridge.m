// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
#import "PlayerBridge.h"
#import <AppKit/AppKit.h>

@implementation OruviPlayerBridge {
    NSRunningApplication *_player;
}
- (BOOL)connectToRunningPlayer:(NSString *)bundleID {
    self.error = nil;
    if (_app && !_player.terminated && _app.running) return YES;
    [self reset];
    for (NSRunningApplication *player in [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID]) {
        if (player.terminated || player.processIdentifier <= 0) continue;
        // A PID-bound Apple Event cannot relaunch an app that quit between reads.
        _app = [[SBApplication alloc] initWithProcessIdentifier:player.processIdentifier];
        if (!_app) continue;
        _player = player;
        _app.delegate = self;
        _app.timeout = 45; // Apple Event timeout in ticks (0.75 s).
        return YES;
    }
    return NO;
}
- (void)reset {
    _app.delegate = nil;
    _app = nil;
    _player = nil;
    self.error = nil;
    self.options = nil;
    self.optionsReadAt = -INFINITY;
}
- (id)eventDidFail:(const AppleEvent *)event withError:(NSError *)error {
    self.error = error;
    return nil;
}
@end
