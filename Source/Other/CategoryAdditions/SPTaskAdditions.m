//
//  SPTaskAdditions.m
//  Sequel Ace
//
//  Created by James on 28/2/2021.
//  Copyright © 2020-2022 Sequel-Ace. All rights reserved.
//

#import "SPTaskAdditions.h"
#import "SPAppController.h"
#import "SPFunctions.h"

@implementation NSTask (SPTaskAdditions)

- (void)SPlaunch{

    [self launch];

    SPMainLoopAsync(^{
        [SPAppDelegate.sshProcessIDs addObject:@(self.processIdentifier)];
        SPLog(@"sshProcessIDs count: %lu", (unsigned long)SPAppDelegate.sshProcessIDs.count);
    });
}

- (void)SPwaitUntilExit{
    pid_t processID = self.processIdentifier;
    [self waitUntilExit];

    // Enqueue both registry updates from the tunnel thread, in launch/exit order.
    SPMainLoopAsync(^{
        [SPAppDelegate.sshProcessIDs removeObject:@(processID)];
        SPLog(@"sshProcessIDs count: %lu", (unsigned long)SPAppDelegate.sshProcessIDs.count);
    });
}

@end
