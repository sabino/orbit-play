#pragma once
#import <Foundation/Foundation.h>
#include "../src/core/catalog.hpp"

enum class OrbitCacheGroup { Artwork, Store };

void OrbitReadArtwork(NSString *address, void (^completion)(NSData *data));
void OrbitSaveArtwork(NSString *address, NSData *data);
void OrbitFetchStoreMetadata(gnx::Http& http, const std::vector<gnx::Game*>& games,
                             const std::string& market, const std::string& language, bool details);
