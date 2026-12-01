#import "cache.hpp"
#import <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <map>

namespace {
dispatch_queue_t diskQueue() {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("pro.sabino.xcloud.cache", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

NSString *directory(OrbitCacheGroup group) {
    NSString *cache = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    return [[cache stringByAppendingPathComponent:@"OrbitPlay"]
        stringByAppendingPathComponent:group == OrbitCacheGroup::Artwork ? @"Artwork" : @"Store"];
}

NSString *pathFor(OrbitCacheGroup group, NSString *key) {
    NSData *bytes = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    char name[2 * CC_SHA256_DIGEST_LENGTH + 1] = {};
    constexpr char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < sizeof digest; ++i) {
        name[2*i] = hex[digest[i] >> 4];
        name[2*i+1] = hex[digest[i] & 15];
    }
    return [directory(group) stringByAppendingPathComponent:@(name)];
}

NSUInteger entryLimit(OrbitCacheGroup group) { return group == OrbitCacheGroup::Artwork ? 2 << 20 : 128 << 10; }
NSTimeInterval ttl(OrbitCacheGroup group) { return (group == OrbitCacheGroup::Artwork ? 30 : 7) * 86400; }

NSData *read(OrbitCacheGroup group, NSString *key) {
    NSString *path = pathFor(group, key);
    NSDictionary *stat = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    NSDate *modified = stat[NSFileModificationDate];
    if (!modified || [stat[NSFileSize] unsignedLongLongValue] > entryLimit(group) ||
        -[modified timeIntervalSinceNow] > ttl(group)) return nil;
    return [NSData dataWithContentsOfFile:path];
}

void trim(OrbitCacheGroup group) {
    NSString *folder = directory(group);
    NSFileManager *files = [NSFileManager defaultManager];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray new];
    NSUInteger size = 0;
    for (NSString *name in [files contentsOfDirectoryAtPath:folder error:nil]) {
        NSString *path = [folder stringByAppendingPathComponent:name];
        NSDictionary *info = [files attributesOfItemAtPath:path error:nil];
        NSDate *date = info[NSFileModificationDate];
        if (!date) continue;
        NSUInteger bytes = [info[NSFileSize] unsignedIntegerValue];
        if (-[date timeIntervalSinceNow] > ttl(group)) {
            [files removeItemAtPath:path error:nil];
            continue;
        }
        [entries addObject:@{@"path":path, @"size":@(bytes), @"date":date}];
        size += bytes;
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"date"] compare:b[@"date"]];
    }];
    NSUInteger budget = group == OrbitCacheGroup::Artwork ? 40 << 20 : 8 << 20;
    for (NSDictionary *entry in entries) {
        if (size <= budget) break;
        if ([files removeItemAtPath:entry[@"path"] error:nil]) size -= [entry[@"size"] unsignedIntegerValue];
    }
}

void save(OrbitCacheGroup group, NSString *key, NSData *data) {
    if (!data.length || data.length > entryLimit(group)) return;
    NSString *folder = directory(group);
    NSFileManager *files = [NSFileManager defaultManager];
    if (![files fileExistsAtPath:folder]) {
        [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if (![data writeToFile:pathFor(group, key) options:NSDataWritingAtomic error:nil]) return;
    static unsigned writes[2] = {};
    if (writes[(unsigned)group]++ % 5 == 0) trim(group);
}

NSString *storeKey(const std::string& product, const std::string& market, const std::string& language, bool details) {
    return [NSString stringWithFormat:@"v1/%@/%@/%@/%@", @(market.c_str()), @(language.c_str()),
        @(product.c_str()), details ? @"detail" : @"summary"];
}

std::string field(NSDictionary *value, NSString *key) {
    NSString *string = value[key];
    return [string isKindOfClass:[NSString class]] ? (string.UTF8String ?: "") : "";
}

bool restore(gnx::Game& game, NSData *data, bool details) {
    if (!data) return false;
    id value = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nullptr error:nil];
    if (![value isKindOfClass:[NSDictionary class]]) return false;
    auto title = field(value, @"title");
    if (title.empty()) return false;
    game.name = std::move(title);
    game.release_date = field(value, @"date");
    game.box_art_url = field(value, @"cover");
    game.hero_art_url = field(value, @"hero");
    if (details) {
        game.publisher = field(value, @"publisher");
        game.description = field(value, @"description");
    }
    return true;
}

NSData *encode(const gnx::Game& game, bool details) {
    NSMutableDictionary *entry = [@{@"title":@(game.name.c_str()), @"date":@(game.release_date.c_str()),
        @"cover":@(game.box_art_url.c_str()), @"hero":@(game.hero_art_url.c_str())} mutableCopy];
    if (details) {
        entry[@"publisher"] = @(game.publisher.c_str());
        entry[@"description"] = @(game.description.c_str());
    }
    return [NSPropertyListSerialization dataWithPropertyList:entry format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
}
}

void OrbitReadArtwork(NSString *address, void (^completion)(NSData *data)) {
    dispatch_async(diskQueue(), ^{
        @autoreleasepool { completion(read(OrbitCacheGroup::Artwork, address)); }
    });
}

void OrbitSaveArtwork(NSString *address, NSData *data) {
    dispatch_async(diskQueue(), ^{
        @autoreleasepool { save(OrbitCacheGroup::Artwork, address, data); }
    });
}

void OrbitFetchStoreMetadata(gnx::Http& http, const std::vector<gnx::Game*>& games,
                             const std::string& market, const std::string& language, bool details) {
    std::map<std::string, std::vector<gnx::Game*>> products;
    for (auto *game : games) {
        if (!game->product_id.empty()) products[gnx::search_key(game->product_id)].push_back(game);
    }
    std::vector<gnx::Game*> missing;
    auto *missingOutput = &missing;
    auto *productList = &products;
    dispatch_sync(diskQueue(), ^{
        @autoreleasepool {
            for (const auto& product : *productList) {
                NSData *data = read(OrbitCacheGroup::Store, storeKey(product.first, market, language, details));
                for (auto *game : product.second) {
                    if (!restore(*game, data, details)) {
                        game->name.clear();
                        missingOutput->push_back(game);
                    }
                }
            }
        }
    });
    gnx::fetch_names(http, missing, market, language, details);
    if (language != "en-US") {
        std::vector<gnx::Game*> fallback;
        for (auto *game : missing) if (game->name.empty()) fallback.push_back(game);
        gnx::fetch_names(http, fallback, market, "en-US", details);
    }
    // Save the returned fields only. Account ownership and session credentials
    // never enter the public metadata cache.
    NSMutableDictionary<NSString *, NSData *> *records = [NSMutableDictionary new];
    for (auto *game : missing) {
        if (game->name.empty()) continue;
        NSString *key = storeKey(gnx::search_key(game->product_id), market, language, details);
        if (!records[key]) records[key] = encode(*game, details);
    }
    if (records.count) dispatch_async(diskQueue(), ^{
        @autoreleasepool {
            [records enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSData *data, BOOL *stop) {
                save(OrbitCacheGroup::Store, key, data);
            }];
        }
    });
}
