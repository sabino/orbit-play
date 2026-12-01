#pragma once

#include <sys/socket.h>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>

namespace gnx::stream {

class CastSender {
public:
    enum class State { Connecting, WaitingForVideo, Playing, Failed };

    CastSender(const sockaddr_storage& address, socklen_t size);
    ~CastSender();
    void stop();
    State state() const;
    void seed_video_config(const uint8_t* data, size_t size);
    // Called by the Xbox receiver thread with already assembled Annex B or one Opus packet.
    void video(const uint8_t* data, size_t size, uint32_t rtp_timestamp);
    void audio(const uint8_t* data, size_t size, uint32_t rtp_timestamp);
    bool needs_keyframe();
    std::string error() const;

private:
    struct Transport;
    std::unique_ptr<Transport> transport_;
};

}
