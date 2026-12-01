#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>

#include "media.hpp"

#include <algorithm>
#include <cstring>
#include <utility>

namespace gnx::stream {

void VideoDecoder::init(void* display) {
    display_ = display;
    frame_ = 0;
    need_keyframe_ = true;
    error_ = false;
}

void VideoDecoder::shutdown() {
    AVSampleBufferDisplayLayer *layer = (__bridge AVSampleBufferDisplayLayer *)display_;
    [layer flushAndRemoveImage];
    display_ = nullptr;
    if (format_) CFRelease(std::exchange(format_, nullptr));
    sps_.clear();
    pps_.clear();
    dimensions_ = {};
}

bool VideoDecoder::take_error() { return std::exchange(error_, false); }

void VideoDecoder::set_output_enabled(bool enabled) {
    if (output_enabled_ == enabled) return;
    output_enabled_ = enabled;
    need_keyframe_ = true;
    AVSampleBufferDisplayLayer *layer = (__bridge AVSampleBufferDisplayLayer *)display_;
    [layer flushAndRemoveImage];
}

std::vector<uint8_t> VideoDecoder::annexb_video_config() const {
    if (sps_.empty() || pps_.empty()) return {};
    std::vector<uint8_t> data{0, 0, 0, 1};
    data.insert(data.end(), sps_.begin(), sps_.end());
    data.insert(data.end(), {0, 0, 0, 1});
    data.insert(data.end(), pps_.begin(), pps_.end());
    return data;
}

namespace {
size_t start_code(const uint8_t* data, size_t size, size_t& offset) {
    for (; offset + 2 < size; ++offset) {
        if (data[offset] != 0 || data[offset + 1] != 0) continue;
        if (data[offset + 2] == 1) return 3;
        if (offset + 3 < size && data[offset + 2] == 0 && data[offset + 3] == 1) return 4;
    }
    return 0;
}
}

bool VideoDecoder::decode(const uint8_t* data, size_t size) {
    if (!display_ || !data || size > 2 * 1024 * 1024) return false;
    AVSampleBufferDisplayLayer *layer = (__bridge AVSampleBufferDisplayLayer *)display_;
    std::vector<uint8_t> avcc;
    if (output_enabled_) avcc.reserve(size);
    bool config_updated = false;
    bool keyframe = false, picture = false;
    size_t position = 0, prefix = start_code(data, size, position);
    while (prefix) {
        const size_t begin = position + prefix;
        position = begin;
        prefix = start_code(data, size, position);
        if (!prefix) position = size;
        const size_t length = position - begin;
        if (!length) continue;
        const uint8_t type = data[begin] & 0x1f;
        if (type == 7 || type == 8) {
            if (length > 4096) return false;
            auto& entry = type == 7 ? sps_ : pps_;
            if (entry.size() != length || std::memcmp(entry.data(), data + begin, length) != 0) {
                entry.assign(data + begin, data + position);
                config_updated = true;
            }
            continue;
        }
        if (type >= 1 && type <= 5) picture = true;
        if (type == 5) keyframe = true;
        if (!output_enabled_) continue;
        avcc.push_back(static_cast<uint8_t>(length >> 24));
        avcc.push_back(static_cast<uint8_t>(length >> 16));
        avcc.push_back(static_cast<uint8_t>(length >> 8));
        avcc.push_back(static_cast<uint8_t>(length));
        avcc.insert(avcc.end(), data + begin, data + position);
    }

    if (config_updated || (output_enabled_ && layer.status == AVQueuedSampleBufferRenderingStatusFailed)) {
        [layer flush];
        if (format_) CFRelease(std::exchange(format_, nullptr));
        need_keyframe_ = true;
    }
    if (!format_ && !sps_.empty() && !pps_.empty()) {
        const uint8_t* parameters[] = {sps_.data(), pps_.data()};
        const size_t lengths[] = {sps_.size(), pps_.size()};
        if (CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,
                2, parameters, lengths, 4, &format_) != noErr) {
            error_ = true;
            return false;
        }
        dimensions_ = CMVideoFormatDescriptionGetDimensions(format_);
    }
    if (!format_ || !picture || (need_keyframe_ && !keyframe)) return false;
    if (!output_enabled_) {
        need_keyframe_ = false;
        return true;
    }
    if (![layer isReadyForMoreMediaData]) {
        [layer flush];
        need_keyframe_ = error_ = true;
        return false;
    }

    CMBlockBufferRef block = nullptr;
    OSStatus status = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, avcc.size(),
        kCFAllocatorDefault, nullptr, 0, avcc.size(), kCMBlockBufferAssureMemoryNowFlag, &block);
    if (status == noErr) status = CMBlockBufferReplaceDataBytes(avcc.data(), block, 0, avcc.size());
    CMSampleBufferRef sample = nullptr;
    size_t length = avcc.size();
    CMSampleTimingInfo timing = { CMTimeMake(1, 60), CMTimeMake(frame_++, 60), kCMTimeInvalid };
    if (status == noErr) {
        status = CMSampleBufferCreateReady(kCFAllocatorDefault, block, format_, 1,
            1, &timing, 1, &length, &sample);
    }
    if (block) CFRelease(block);
    if (status != noErr) {
        need_keyframe_ = error_ = true;
        return false;
    }
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    if (attachments && CFArrayGetCount(attachments)) {
        auto properties = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(properties, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        if (!keyframe) CFDictionarySetValue(properties, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    [layer enqueueSampleBuffer:sample];
    CFRelease(sample);
    need_keyframe_ = false;
    return true;
}

bool AudioPlayer::init() {
    int error = 0;
    decoder_ = opus_decoder_create(device_hz(), 2, &error);
    if (!decoder_ || error != OPUS_OK) { shutdown(); return false; }
    ring_.resize(ring_samples);
    pcm_.resize(5760 * 2);
    AudioStreamBasicDescription format{};
    format.mSampleRate = device_hz();
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    format.mFramesPerPacket = 1;
    format.mBytesPerPacket = format.mBytesPerFrame = 4;
    format.mChannelsPerFrame = 2;
    format.mBitsPerChannel = 16;
    if (AudioQueueNewOutput(&format, output, this, nullptr, nullptr, 0, &queue_) != noErr) {
        shutdown();
        return false;
    }
    for (int i = 0; i < 3; ++i) {
        AudioQueueBufferRef buffer = nullptr;
        if (AudioQueueAllocateBuffer(queue_, samples_per_buffer * sizeof(int16_t), &buffer) != noErr) {
            shutdown();
            return false;
        }
        feed(queue_, buffer);
    }
    if (AudioQueueStart(queue_, nullptr) != noErr) { shutdown(); return false; }
    return true;
}

void AudioPlayer::shutdown() {
    if (queue_) {
        AudioQueueStop(queue_, true);
        AudioQueueDispose(std::exchange(queue_, nullptr), true);
    }
    if (decoder_) opus_decoder_destroy(std::exchange(decoder_, nullptr));
    resync();
    stats_ = {};
}

void AudioPlayer::resync() {
    std::lock_guard<std::mutex> lock(mutex_);
    jitter_.reset();
    head_ = tail_ = used_ = 0;
    if (decoder_) opus_decoder_ctl(decoder_, OPUS_RESET_STATE);
}

void AudioPlayer::set_gain(float gain) {
    std::lock_guard<std::mutex> lock(mutex_);
    gain_ = gain;
}

AudioPlayer::Stats AudioPlayer::stats() const {
    std::lock_guard<std::mutex> lock(mutex_);
    auto copy = stats_;
    copy.queue_ms = static_cast<uint32_t>(used_ / 96);
    return copy;
}

void AudioPlayer::submit(uint16_t seq, const uint8_t* data, size_t size) {
    if (!decoder_ || size > 4096) return;
    std::lock_guard<std::mutex> lock(mutex_);
    ++stats_.received;
    auto lost = jitter_.lost();
    jitter_.push(seq, data, size);
    while (jitter_.pop(packet_)) {
        int count = opus_decode(decoder_, packet_.data(), static_cast<int>(packet_.size()),
            pcm_.data(), static_cast<int>(pcm_.size() / 2), 0);
        if (count < 0) { ++stats_.failed; continue; }
        ++stats_.played;
        stats_.frames += count;
        size_t samples = std::min(static_cast<size_t>(count) * 2, ring_samples);
        size_t discard = samples > ring_samples - used_ ? samples - (ring_samples - used_) : 0;
        head_ = (head_ + discard) % ring_samples;
        used_ -= discard;
        stats_.dropped_ms += discard / 96;
        for (size_t i = 0; i < samples; ++i) {
            ring_[tail_] = static_cast<int16_t>(std::clamp(pcm_[i] * gain_, -32768.0f, 32767.0f));
            tail_ = (tail_ + 1) % ring_samples;
        }
        used_ += samples;
    }
    stats_.lost += jitter_.lost() - lost;
}

void AudioPlayer::output(void* player, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    static_cast<AudioPlayer *>(player)->feed(queue, buffer);
}

void AudioPlayer::feed(AudioQueueRef queue, AudioQueueBufferRef buffer) {
    auto* samples = static_cast<int16_t *>(buffer->mAudioData);
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const size_t count = std::min(samples_per_buffer, used_);
        for (size_t i = 0; i < count; ++i) {
            samples[i] = ring_[head_];
            head_ = (head_ + 1) % ring_samples;
        }
        used_ -= count;
        stats_.out_samples += count / 2;
        if (count < samples_per_buffer) {
            ++stats_.underruns;
            std::fill(samples + count, samples + samples_per_buffer, 0);
        }
    }
    buffer->mAudioDataByteSize = samples_per_buffer * sizeof(int16_t);
    AudioQueueEnqueueBuffer(queue, buffer, 0, nullptr);
}

}
