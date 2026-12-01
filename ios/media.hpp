#pragma once

#include <CoreMedia/CoreMedia.h>
#include <AudioToolbox/AudioToolbox.h>
#include <opus/opus.h>

#include <cstdint>
#include <mutex>
#include <vector>

#include "../src/switch/stream/audio_jitter.hpp"

namespace gnx::stream {

class VideoDecoder {
public:
    void init(void* display);
    void shutdown();
    bool decode(const uint8_t* data, size_t size);
    bool take_error();
    void set_output_enabled(bool enabled);
    std::vector<uint8_t> annexb_video_config() const;
    void* texture() const { return display_; }
    int width() const { return dimensions_.width; }
    int height() const { return dimensions_.height; }

private:
    void* display_ = nullptr;
    CMVideoFormatDescriptionRef format_ = nullptr;
    CMVideoDimensions dimensions_{};
    std::vector<uint8_t> sps_, pps_;
    bool need_keyframe_ = true;
    bool error_ = false;
    bool output_enabled_ = true;
    int64_t frame_ = 0;
};

class AudioPlayer {
public:
    bool init();
    void shutdown();
    void submit(uint16_t seq, const uint8_t* data, size_t size);
    void resync();
    void set_gain(float gain);
    int device_hz() const { return 48000; }

    struct Stats {
        uint32_t received = 0, played = 0, failed = 0, lost = 0, underruns = 0;
        uint32_t dropped_ms = 0, queue_ms = 0, frames = 0, out_samples = 0;
        uint32_t ema_ms = 0;
        int32_t adj_ppm = 0;
    };
    Stats stats() const;

private:
    static void output(void* player, AudioQueueRef queue, AudioQueueBufferRef buffer);
    void feed(AudioQueueRef queue, AudioQueueBufferRef buffer);
    static constexpr size_t samples_per_buffer = 960 * 2;
    static constexpr size_t ring_samples = samples_per_buffer * 6;

    mutable std::mutex mutex_;
    AudioQueueRef queue_ = nullptr;
    OpusDecoder* decoder_ = nullptr;
    AudioJitterBuffer jitter_;
    std::vector<uint8_t> packet_;
    std::vector<int16_t> pcm_, ring_;
    size_t head_ = 0, tail_ = 0, used_ = 0;
    float gain_ = 1;
    Stats stats_{};
};

}
