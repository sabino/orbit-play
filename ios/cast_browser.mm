#import "cast_browser.hpp"

#include <netinet/in.h>

@implementation OrbitCastBrowser {
    NSNetServiceBrowser *_browser;
    NSNetService *_resolving;
    NSMutableDictionary<NSString *, NSNetService *> *_services;
    void (^_discovered)(NSArray<NSNetService *> *);
    void (^_resolved)(NSData *);
}

- (void)discover:(void (^)(NSArray<NSNetService *> *))finished {
    [self cancel];
    _services = [NSMutableDictionary new];
    _discovered = [finished copy];
    _browser = [NSClassFromString(@"NSNetServiceBrowser") new];
    _browser.delegate = self;
    [_browser searchForServicesOfType:@"_googlecast._tcp." inDomain:@""];
    [self performSelector:@selector(finishDiscovery) withObject:nil afterDelay:2.5];
}

- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didFindService:(NSNetService *)service moreComing:(BOOL)more {
    _services[service.name] = service;
    [service startMonitoring];
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didRemoveService:(NSNetService *)service moreComing:(BOOL)more {
    [_services[service.name] stopMonitoring];
    [_services removeObjectForKey:service.name];
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didNotSearch:(NSDictionary *)error {
    [self finishDiscovery];
}
- (void)finishDiscovery {
    void (^finished)(NSArray *) = _discovered;
    if (!finished) return;
    NSArray *sorted = [_services.allValues sortedArrayUsingComparator:^NSComparisonResult(NSNetService *a, NSNetService *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    [self cancel];
    finished(sorted);
}

- (void)resolve:(NSNetService *)device result:(void (^)(NSData *))finished {
    [self cancel];
    _resolving = device;
    _resolved = [finished copy];
    device.delegate = self;
    [device resolveWithTimeout:4];
}
- (void)netServiceDidResolveAddress:(NSNetService *)service {
    NSData *address = nil;
    for (NSData *candidate in service.addresses) {
        if (candidate.length < sizeof(struct sockaddr)) continue;
        auto* endpoint = static_cast<const sockaddr*>(candidate.bytes);
        if (endpoint->sa_family == AF_INET && candidate.length == sizeof(sockaddr_in)) {
            address = candidate;
            break;
        }
        if (!address && endpoint->sa_family == AF_INET6 && candidate.length == sizeof(sockaddr_in6))
            address = candidate;
    }
    [self finishResolution:address];
}
- (void)netService:(NSNetService *)service didNotResolve:(NSDictionary *)error {
    [self finishResolution:nil];
}
- (void)finishResolution:(NSData *)address {
    void (^finished)(NSData *) = _resolved;
    [self cancel];
    if (finished) finished(address);
}
- (void)cancel {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishDiscovery) object:nil];
    _browser.delegate = nil;
    [_browser stop];
    _browser = nil;
    for (NSNetService *service in _services.allValues) [service stopMonitoring];
    _resolving.delegate = nil;
    [_resolving stop];
    _resolving = nil;
    _discovered = nil;
    _resolved = nil;
    _services = nil;
}

@end
