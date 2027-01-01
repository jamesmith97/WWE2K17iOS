// The player's bug report: what happened, some pictures, and the logs, sent to the developer.

#pragma once

#import <UIKit/UIKit.h>

@interface ReportSheet : UIViewController
- (instancetype)initWithLogs:(NSArray<NSURL*>*)logs crashed:(BOOL)crashed;
@end
