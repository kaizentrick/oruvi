// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
#import <ScriptingBridge/ScriptingBridge.h>

/// One serial queue owns each bridge. A cover read never shares the playback proxy.
@interface OruviPlayerBridge<Application : SBApplication *> : NSObject <SBApplicationDelegate>
@property (nonatomic, strong, readonly) Application app;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, copy) NSDictionary *options;
@property (nonatomic) double optionsReadAt;
- (BOOL)connectToRunningPlayer:(NSString *)bundleID;
- (void)reset;
@end
