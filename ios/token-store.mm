#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <stdexcept>
#include <string>

namespace gnx {

static NSDictionary *tokenQuery(const std::string& account) {
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"pro.sabino.xcloud-ipad",
        (__bridge id)kSecAttrAccount: @(account.c_str())
    };
}

std::string read_ios_token(const std::string& account) {
    NSMutableDictionary *query = [tokenQuery(account) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef result = nullptr;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return {};
    if (status != errSecSuccess) throw std::runtime_error("Could not read the sign-in from Keychain");
    NSData *data = CFBridgingRelease(result);
    return std::string(static_cast<const char *>(data.bytes), data.length);
}

void write_ios_token(const std::string& account, const std::string& token) {
    NSDictionary *query = tokenQuery(account);
    if (token.empty()) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status != errSecSuccess && status != errSecItemNotFound)
            throw std::runtime_error("Could not remove the sign-in from Keychain");
        return;
    }
    NSDictionary *value = @{
        (__bridge id)kSecValueData: [NSData dataWithBytes:token.data() length:token.size()]
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)value);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:value];
        item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)item, nullptr);
    }
    if (status != errSecSuccess) throw std::runtime_error("Could not save the sign-in to Keychain");
}

}  // namespace gnx
