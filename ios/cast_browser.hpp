#pragma once
#import <Foundation/Foundation.h>

@interface OrbitCastBrowser : NSObject<NSNetServiceBrowserDelegate, NSNetServiceDelegate>
- (void)discover:(void (^)(NSArray<NSNetService *> *devices))finished;
- (void)resolve:(NSNetService *)device result:(void (^)(NSData *address))finished;
- (void)cancel;
@end
