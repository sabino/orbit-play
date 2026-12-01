#import <Foundation/Foundation.h>

#include "../src/core/http.hpp"

#include <stdexcept>
#include <cstring>

namespace gnx {

Http::Http() = default;
Http::~Http() = default;

std::string Http::urlencode(const std::string& value) {
    constexpr char hex[] = "0123456789ABCDEF";
    std::string encoded;
    for (unsigned char byte : value) {
        if ((byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z') ||
            (byte >= '0' && byte <= '9') || byte == '-' || byte == '_' ||
            byte == '.' || byte == '~') {
            encoded += static_cast<char>(byte);
        } else {
            encoded += '%';
            encoded += hex[byte >> 4];
            encoded += hex[byte & 15];
        }
    }
    return encoded;
}

HttpResponse Http::get(const std::string& url, const std::vector<std::string>& headers) {
    return request("GET", url, nullptr, headers);
}

HttpResponse Http::post(const std::string& url, const std::string& body,
                        const std::vector<std::string>& headers) {
    return request("POST", url, &body, headers);
}

HttpResponse Http::del(const std::string& url, const std::vector<std::string>& headers) {
    return request("DELETE", url, nullptr, headers);
}

HttpResponse Http::request(const char* method, const std::string& url,
                           const std::string* body, const std::vector<std::string>& headers) {
    @autoreleasepool {
        NSURL *address = [NSURL URLWithString:@(url.c_str())];
        if (!address.host.length || ![address.scheme isEqualToString:@"https"])
            throw std::runtime_error("Invalid HTTPS address");

        const bool closing = std::strcmp(method, "DELETE") == 0;
        NSMutableURLRequest *request = [NSClassFromString(@"NSMutableURLRequest") requestWithURL:address
            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:(closing ? 4 : 15)];
        request.HTTPMethod = @(method);
        if (body) request.HTTPBody = [NSData dataWithBytes:body->data() length:body->size()];
        for (const auto& header : headers) {
            auto separator = header.find(':');
            if (separator == std::string::npos) continue;
            NSString *field = @(header.substr(0, separator).c_str());
            NSString *value = [@(header.substr(separator + 1).c_str())
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            [request setValue:value forHTTPHeaderField:field];
        }
        static NSURLSession *session;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSURLSessionConfiguration *configuration = [NSClassFromString(@"NSURLSessionConfiguration") ephemeralSessionConfiguration];
            configuration.timeoutIntervalForResource = 20;
            configuration.HTTPCookieStorage = nil;
            session = [NSClassFromString(@"NSURLSession") sessionWithConfiguration:configuration];
        });

        dispatch_semaphore_t completed = dispatch_semaphore_create(0);
        __block NSData *responseData = nil;
        __block NSHTTPURLResponse *response = nil;
        __block NSError *failure = nil;
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request
            completionHandler:^(NSData *data, NSURLResponse *reply, NSError *error) {
                responseData = data;
                response = (NSHTTPURLResponse *)reply;
                failure = error;
                dispatch_semaphore_signal(completed);
            }];
        [task resume];
        while (dispatch_semaphore_wait(completed, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC))) {
            if (abort_flag_ && abort_flag_->load()) {
                [task cancel];
                throw std::runtime_error("Request cancelled");
            }
        }
        if (failure || ![response isKindOfClass:NSClassFromString(@"NSHTTPURLResponse")])
            throw std::runtime_error("HTTPS request to " + std::string(address.host.UTF8String) +
                                     " failed (" + std::to_string(failure ? failure.code : 0) + ")");
        HttpResponse result;
        result.status = response.statusCode;
        if (responseData.length)
            result.body.assign(static_cast<const char *>(responseData.bytes), responseData.length);
        return result;
    }
}

}  // namespace gnx
