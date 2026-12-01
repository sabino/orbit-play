#include "cast_sender.hpp"
#include "../vendor/json.hpp"

#include <mbedtls/aes.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/ssl.h>

#include <arpa/inet.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <mutex>
#include <stdexcept>
#include <thread>
#include <vector>

// Cast v2 and Cast Streaming wire formats follow Chromium Open Screen's
// cast/protocol documentation. classic-chromecast-caster served as an
// interoperability reference for the built-in Chrome Mirroring receiver.
namespace gnx::stream {
namespace {
using json = nlohmann::json;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using Bytes = std::vector<uint8_t>;
constexpr char platform[] = "receiver-0";
constexpr char app_id[] = "0F5096E8";
constexpr char receiver_ns[] = "urn:x-cast:com.google.cast.receiver";
constexpr char connection_ns[] = "urn:x-cast:com.google.cast.tp.connection";
constexpr char heartbeat_ns[] = "urn:x-cast:com.google.cast.tp.heartbeat";
constexpr char streaming_ns[] = "urn:x-cast:com.google.cast.webrtc";
constexpr size_t max_message = 64 * 1024;
constexpr size_t max_video_buffer = 2 * 1024 * 1024;

void put16(uint8_t* out, uint16_t n) { out[0] = n >> 8; out[1] = n; }
void put32(uint8_t* out, uint32_t n) { put16(out, n >> 16); put16(out + 2, n); }
uint16_t get16(const uint8_t* in) { return static_cast<uint16_t>((in[0] << 8) | in[1]); }
uint32_t get32(const uint8_t* in) { return (static_cast<uint32_t>(get16(in)) << 16) | get16(in + 2); }

struct Socket {
    int fd = -1;
    ~Socket() { if (fd >= 0) close(fd); }
    Socket() = default;
    Socket(const Socket&) = delete;
    void open(int family, int type) {
        fd = socket(family, type, 0);
        if (fd < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0)
            throw std::runtime_error("Could not open the Cast connection.");
#ifdef SO_NOSIGPIPE
        const int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    }
};

void varint(Bytes& out, size_t n) {
    for (; n >= 128; n >>= 7) out.push_back(static_cast<uint8_t>(n) | 128);
    out.push_back(n);
}
void field(Bytes& out, int id, const std::string& value) {
    out.push_back((id << 3) | 2);
    varint(out, value.size());
    out.insert(out.end(), value.begin(), value.end());
}
bool varint(const uint8_t*& in, const uint8_t* end, uint64_t& value) {
    value = 0;
    for (unsigned bits = 0; in != end && bits < 64; bits += 7) {
        uint8_t byte = *in++;
        value |= static_cast<uint64_t>(byte & 127) << bits;
        if (!(byte & 128)) return true;
    }
    return false;
}

struct Message {
    std::string source, name;
    json data;
};
Message unpack(const uint8_t* in, size_t length) {
    const uint8_t* end = in + length;
    Message message;
    while (in < end) {
        uint64_t key, amount;
        if (!varint(in, end, key) || !varint(in, end, amount)) break;
        if ((key & 7) == 0) continue;
        if ((key & 7) != 2 || amount > static_cast<size_t>(end - in)) break;
        auto text = reinterpret_cast<const char*>(in);
        switch (key >> 3) {
            case 2: message.source.assign(text, amount); break;
            case 4: message.name.assign(text, amount); break;
            case 6: message.data = json::parse(text, text + amount, nullptr, false); break;
        }
        in += amount;
    }
    return message;
}

struct Control {
    Socket socket;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context randomness;
    mbedtls_ssl_config config;
    mbedtls_ssl_context ssl;
    mbedtls_net_context network;
    std::atomic<bool>& stopping;
    Bytes received;
    const std::string sender = "sender-orbit";

    explicit Control(std::atomic<bool>& quit) : stopping(quit) {
        mbedtls_entropy_init(&entropy);
        mbedtls_ctr_drbg_init(&randomness);
        mbedtls_ssl_config_init(&config);
        mbedtls_ssl_init(&ssl);
        mbedtls_net_init(&network);
    }
    ~Control() {
        mbedtls_ssl_free(&ssl);
        mbedtls_ssl_config_free(&config);
        mbedtls_ctr_drbg_free(&randomness);
        mbedtls_entropy_free(&entropy);
    }
    void wait(short events, Clock::time_point until, bool closing = false) {
        if ((!closing && stopping) || Clock::now() >= until)
            throw std::runtime_error("Cast receiver timed out.");
        pollfd info{socket.fd, events, 0};
        poll(&info, 1, 20);
    }
    void open(const sockaddr_storage& address, socklen_t size) {
        socket.open(address.ss_family, SOCK_STREAM);
        auto until = Clock::now() + 5s;
        if (connect(socket.fd, reinterpret_cast<const sockaddr*>(&address), size) != 0) {
            if (errno != EINPROGRESS) throw std::runtime_error("Could not reach the Cast receiver.");
            pollfd info{socket.fd, POLLOUT, 0};
            while (poll(&info, 1, 20) <= 0) {
                if (stopping || Clock::now() >= until)
                    throw std::runtime_error("Could not reach the Cast receiver.");
            }
            int status = 0;
            socklen_t length = sizeof(status);
            if (getsockopt(socket.fd, SOL_SOCKET, SO_ERROR, &status, &length) || status)
                throw std::runtime_error("Could not reach the Cast receiver.");
        }
        const unsigned char tag[] = "Orbit Cast";
        if (mbedtls_ctr_drbg_seed(&randomness, mbedtls_entropy_func, &entropy, tag, sizeof(tag)) ||
            mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                        MBEDTLS_SSL_PRESET_DEFAULT))
            throw std::runtime_error("Could not initialize Cast encryption.");
        // Cast receivers use device certificates and this connection is to the
        // local endpoint selected in the picker. It carries no Xbox credentials.
        mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_NONE);
        mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &randomness);
        if (mbedtls_ssl_setup(&ssl, &config)) throw std::runtime_error("Could not initialize Cast encryption.");
        network.fd = socket.fd;
        mbedtls_ssl_set_bio(&ssl, &network, mbedtls_net_send, mbedtls_net_recv, nullptr);
        for (;;) {
            int status = mbedtls_ssl_handshake(&ssl);
            if (!status) break;
            if (status != MBEDTLS_ERR_SSL_WANT_READ && status != MBEDTLS_ERR_SSL_WANT_WRITE)
                throw std::runtime_error("Cast receiver could not establish TLS.");
            wait(status == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT, until);
        }
    }
    void send(const std::string& destination, const char* name, const json& data, bool closing = false) {
        Bytes out{0, 0, 0, 0, 8, 0};
        field(out, 2, sender);
        field(out, 3, destination);
        field(out, 4, name);
        out.insert(out.end(), {40, 0});
        field(out, 6, data.dump());
        put32(out.data(), static_cast<uint32_t>(out.size() - 4));
        auto until = Clock::now() + (closing ? 120ms : 2000ms);
        for (size_t written = 0; written < out.size();) {
            int status = mbedtls_ssl_write(&ssl, out.data() + written, out.size() - written);
            if (status > 0) written += status;
            else if (status == MBEDTLS_ERR_SSL_WANT_READ || status == MBEDTLS_ERR_SSL_WANT_WRITE)
                wait(status == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT, until, closing);
            else throw std::runtime_error("Cast receiver disconnected.");
        }
    }
    bool read(Message& message) {
        std::array<uint8_t, 4096> buffer;
        for (;;) {
            if (received.size() >= 4) {
                size_t length = get32(received.data());
                if (length > max_message) throw std::runtime_error("Invalid Cast receiver response.");
                if (received.size() >= length + 4) {
                    message = unpack(received.data() + 4, length);
                    received.erase(received.begin(), received.begin() + length + 4);
                    return true;
                }
            }
            int status = mbedtls_ssl_read(&ssl, buffer.data(), buffer.size());
            if (status == MBEDTLS_ERR_SSL_WANT_READ || status == MBEDTLS_ERR_SSL_WANT_WRITE) return false;
            if (status <= 0) throw std::runtime_error("Cast receiver disconnected.");
            received.insert(received.end(), buffer.begin(), buffer.begin() + status);
        }
    }
    std::string type(const Message& message) {
        if (!message.data.is_object()) return {};
        auto type = message.data.value("type", "");
        if (message.name == heartbeat_ns && type == "PING" && !message.source.empty())
            send(message.source, heartbeat_ns, {{"type", "PONG"}});
        return type;
    }
    json response(const char* name, const char* identifier, int id) {
        auto until = Clock::now() + 8s;
        for (Message message;;) {
            if (read(message)) {
                auto event = type(message);
                if (message.name == name && !event.empty() && message.data.value(identifier, 0) == id)
                    return message.data;
            }
            wait(POLLIN, until);
        }
    }
    void connect_to(const std::string& destination) {
        send(destination, connection_ns, {{"type", "CONNECT"}, {"userAgent", "Orbit Play"},
            {"connType", 0}, {"origin", json::object()}});
    }
};

std::string hex(const std::array<uint8_t, 16>& value) {
    constexpr char digits[] = "0123456789abcdef";
    std::string result;
    for (uint8_t byte : value) {
        result += digits[byte >> 4];
        result += digits[byte & 15];
    }
    return result;
}

struct Frame {
    Bytes bytes;
    Clock::time_point captured;
    uint32_t timestamp = 0;
    bool video = false, keyframe = false;
};
struct SentFrame {
    Frame frame;
    uint32_t id = 0;
    uint16_t sequence = 0;
    size_t retry_cursor = 0;
};

struct Track {
    const bool video;
    const uint32_t clock_rate;
    const char* codec;
    const uint8_t payload_type;
    uint32_t ssrc = 0, next_id = 0, acknowledged = 0, packets = 0, octets = 0;
    uint16_t sequence = 0;
    uint32_t initial_rtp = 0, clock_offset = 0, last_rtp = 0, last_cast_timestamp = 0;
    uint32_t peer_ssrc = 0;
    Clock::time_point last_capture{}, last_report{};
    std::array<uint8_t, 16> key{}, mask{};
    std::deque<SentFrame> cache;
    size_t cache_size = 0;
    bool resume_at_idr = false;
    mbedtls_aes_context aes;
    static constexpr size_t payload_size = 1181;

    explicit Track(bool picture) : video(picture), clock_rate(picture ? 90000 : 48000),
        codec(picture ? "h264" : "opus"), payload_type(picture ? 96 : 127) { mbedtls_aes_init(&aes); }
    ~Track() { mbedtls_aes_free(&aes); }
    json offer(Control& control, int index) {
        if (mbedtls_ctr_drbg_random(&control.randomness, key.data(), key.size()) ||
            mbedtls_ctr_drbg_random(&control.randomness, mask.data(), mask.size()) ||
            mbedtls_ctr_drbg_random(&control.randomness, reinterpret_cast<uint8_t*>(&ssrc), sizeof(ssrc)) ||
            mbedtls_aes_setkey_enc(&aes, key.data(), 128))
            throw std::runtime_error("Could not initialize Cast encryption.");
        ssrc = (ssrc & 0x3fffffff) + 1;
        json stream{{"index", index}, {"type", video ? "video_source" : "audio_source"},
            {"codecName", codec}, {"rtpProfile", "cast"}, {"rtpPayloadType", payload_type},
            {"ssrc", ssrc}, {"targetDelay", 120}, {"timeBase", "1/" + std::to_string(clock_rate)},
            {"aesKey", hex(key)}, {"aesIvMask", hex(mask)}};
        if (video) {
            stream["maxFrameRate"] = "60000/1000";
            stream["maxBitRate"] = 20000000;
            stream["profile"] = "main";
            stream["level"] = "4.2";
            stream["resolutions"] = {{{"width", 1920}, {"height", 1080}},
                                     {{"width", 1280}, {"height", 720}}};
        } else {
            stream["channels"] = 2;
            stream["bitRate"] = 128000;
        }
        return stream;
    }
    size_t packet_count(const SentFrame& sent) const {
        return (sent.frame.bytes.size() + payload_size - 1) / payload_size;
    }
    void packet(int fd, const SentFrame& sent, size_t id) {
        size_t count = packet_count(sent);
        if (id >= count) return;
        uint8_t data[1200];
        data[0] = 128;
        data[1] = payload_type | (id + 1 == count ? 128 : 0);
        put16(data + 2, sent.sequence + id);
        put32(data + 4, sent.frame.timestamp);
        put32(data + 8, ssrc);
        data[12] = sent.frame.keyframe ? 0xc0 : 0x40;
        data[13] = sent.id;
        put16(data + 14, id);
        put16(data + 16, count - 1);
        data[18] = sent.frame.keyframe ? sent.id : sent.id - 1;
        size_t offset = payload_size * id;
        size_t amount = std::min(payload_size, sent.frame.bytes.size() - offset);
        std::memcpy(data + 19, sent.frame.bytes.data() + offset, amount);
        if (::send(fd, data, amount + 19, 0) > 0) {
            ++packets;
            octets += amount;
        }
    }
    void submit(int fd, Frame frame, Clock::time_point epoch) {
        // The two source RTP clocks have unrelated origins. Anchor them to the
        // same steady clock on their first frames, then preserve RTP cadence.
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(frame.captured - epoch).count();
        auto elapsed_ticks = static_cast<uint32_t>(std::max<int64_t>(0, elapsed) * clock_rate / 1000);
        uint32_t gap = frame.timestamp - last_rtp;
        if (next_id && !video && (gap == 0 || gap > UINT32_MAX - clock_rate)) return;
        if (!next_id || gap > clock_rate * 3) {
            initial_rtp = frame.timestamp;
            clock_offset = next_id ? std::max(elapsed_ticks, last_cast_timestamp + 1) : elapsed_ticks;
        }
        last_rtp = frame.timestamp;
        frame.timestamp = clock_offset + (frame.timestamp - initial_rtp);
        last_cast_timestamp = frame.timestamp;
        last_capture = frame.captured;
        SentFrame sent{std::move(frame), next_id++, sequence};
        sequence += packet_count(sent);

        std::array<uint8_t, 16> counter{}, block{};
        put32(counter.data() + 8, sent.id);
        for (size_t i = 0; i < mask.size(); ++i) counter[i] ^= mask[i];
        size_t offset = 0;
        auto& bytes = sent.frame.bytes;
        mbedtls_aes_crypt_ctr(&aes, bytes.size(), &offset, counter.data(), block.data(),
                              bytes.data(), bytes.data());
        if (!packets) report(fd);
        for (size_t id = 0; id < packet_count(sent); ++id) packet(fd, sent, id);
        while (!cache.empty() && (cache_size + bytes.size() > max_video_buffer || cache.size() >= 60)) {
            cache_size -= cache.front().frame.bytes.size();
            cache.pop_front();
        }
        cache_size += bytes.size();
        cache.push_back(std::move(sent));
    }
    void report(int fd) {
        if (!next_id) return;
        using Wall = std::chrono::system_clock;
        const auto wall = std::chrono::duration_cast<std::chrono::microseconds>(Wall::now().time_since_epoch()).count();
        auto since_capture = std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - last_capture).count();
        uint8_t report[28]{128, 200, 0, 6};
        put32(report + 4, ssrc);
        put32(report + 8, static_cast<uint32_t>(wall / 1000000 + 2208988800ULL));
        put32(report + 12, static_cast<uint32_t>((static_cast<uint64_t>(wall % 1000000) << 32) / 1000000));
        put32(report + 16, last_cast_timestamp + since_capture * clock_rate / 1000000);
        put32(report + 20, packets);
        put32(report + 24, octets);
        ::send(fd, report, sizeof(report), 0);
        last_report = Clock::now();
    }
    bool window_full() const { return next_id - acknowledged >= 56; }
    bool acknowledge(uint8_t id) {
        if (!next_id) return false;
        uint32_t newest = next_id - 1;
        uint32_t full = (newest & ~0xffu) | id;
        if (full > newest) {
            if (full < 256) return false;
            full -= 256;
        }
        if (full + 1 <= acknowledged) return false;
        acknowledged = full + 1;
        while (!cache.empty() && cache.front().id < acknowledged) {
            cache_size -= cache.front().frame.bytes.size();
            cache.pop_front();
        }
        return true;
    }
    SentFrame* find(uint8_t id) {
        for (auto frame = cache.rbegin(); frame != cache.rend(); ++frame)
            if (static_cast<uint8_t>(frame->id) == id) return &*frame;
        return nullptr;
    }
};

unsigned inspect_h264(const uint8_t* data, size_t size, std::array<Bytes, 2>& config) {
    const uint8_t* start = nullptr;
    unsigned types = 0;
    auto record = [&](const uint8_t* end) {
        if (!start || end <= start + 3) return;
        unsigned type = start[3] & 31;
        types |= 1u << type;
        if ((type == 7 || type == 8) && end - start < 4096)
            config[type - 7].assign(start, end);
    };
    for (size_t i = 2; i + 1 < size; ++i) {
        if (data[i] != 1 || data[i - 1] || data[i - 2]) continue;
        const uint8_t* prefix = data + i - 2;
        record(prefix);
        start = prefix;
    }
    record(data + size);
    return types;
}
}

struct CastSender::Transport {
    sockaddr_storage address;
    socklen_t length;
    std::atomic<State> status{State::Connecting};
    std::atomic<bool> stopping{false}, request_keyframe{false};
    std::mutex mutex;
    std::condition_variable wake;
    std::deque<Frame> queue;
    std::array<Bytes, 2> config;
    size_t queued = 0;
    std::string failure;
    bool wait_for_idr = true;
    std::thread worker;

    Transport(const sockaddr_storage& endpoint, socklen_t size)
        : address(endpoint), length(size), worker(&Transport::run, this) {}
    ~Transport() { stop(); if (worker.joinable()) worker.join(); }
    void stop() { stopping = true; wake.notify_one(); }
    void push(const uint8_t* data, size_t size, uint32_t timestamp, bool video) {
        auto state = status.load();
        if (stopping || (state != State::WaitingForVideo && state != State::Playing) || !size || size > max_video_buffer)
            return;
        std::lock_guard<std::mutex> lock(mutex);
        unsigned types = video ? inspect_h264(data, size, config) : 0;
        bool key = !video || (types & (1u << 5));
        if (queue.size() >= 72 || queued + size > max_video_buffer) {
            queue.clear();
            queued = 0;
            wait_for_idr = true;
            request_keyframe = true;
        }
        if (wait_for_idr && (!video || !key)) return;
        Bytes frame;
        if (video && key && ((types & 0x180u) != 0x180u)) {
            for (const auto& parameter : config) frame.insert(frame.end(), parameter.begin(), parameter.end());
        }
        if (queued + frame.size() + size > max_video_buffer) {
            wait_for_idr = true;
            request_keyframe = true;
            return;
        }
        frame.insert(frame.end(), data, data + size);
        queued += frame.size();
        queue.push_back({std::move(frame), Clock::now(), timestamp, video, key});
        wait_for_idr = false;
        wake.notify_one();
    }

    void run() {
        Control control(stopping);
        std::string session;
        try {
            play(control, session);
        } catch (const std::exception& error) {
            if (!stopping) {
                std::lock_guard<std::mutex> lock(mutex);
                failure = error.what();
                status = State::Failed;
            }
        }
        if (!session.empty()) {
            try {
                control.send(platform, receiver_ns, {{"type", "STOP"}, {"requestId", 3}, {"sessionId", session}}, true);
            } catch (const std::exception&) {}
        }
    }

    void play(Control& control, std::string& session) {
        control.open(address, length);
        control.connect_to(platform);
        control.send(platform, receiver_ns, {{"type", "LAUNCH"}, {"appId", app_id}, {"requestId", 2}});
        auto result = control.response(receiver_ns, "requestId", 2);
        std::string destination;
        if (result.value("type", "") == "RECEIVER_STATUS") {
            for (const auto& app : result["status"]["applications"]) {
                if (app.value("appId", "") != app_id) continue;
                session = app.value("sessionId", "");
                destination = app.value("transportId", "");
                break;
            }
        }
        if (destination.empty() || session.empty()) throw std::runtime_error("The receiver could not start mirroring.");
        control.connect_to(destination);
        Track pictures(true), sound(false);
        auto streams = json::array({pictures.offer(control, 0), sound.offer(control, 1)});
        control.send(destination, streaming_ns, {{"type", "OFFER"}, {"seqNum", 1}, {"offer",
            {{"castMode", "mirroring"}, {"supportedStreams", std::move(streams)}}}});
        result = control.response(streaming_ns, "seqNum", 1);
        if (result.value("result", "") != "ok" || !result.contains("answer"))
            throw std::runtime_error("The receiver rejected H.264 and Opus.");
        const auto& answer = result["answer"];
        const auto indexes = answer.value("sendIndexes", std::vector<int>{});
        const auto ssrcs = answer.value("ssrcs", std::vector<uint32_t>{});
        int port = answer.value("udpPort", 0);
        for (size_t i = 0; i < indexes.size() && i < ssrcs.size(); ++i) {
            if (indexes[i] == 0) pictures.peer_ssrc = ssrcs[i];
            if (indexes[i] == 1) sound.peer_ssrc = ssrcs[i];
        }
        if (!pictures.peer_ssrc || !sound.peer_ssrc || port < 1 || port > 65535)
            throw std::runtime_error("The receiver did not accept both video and audio.");
        Socket media;
        sockaddr_storage target = address;
        if (target.ss_family == AF_INET) reinterpret_cast<sockaddr_in*>(&target)->sin_port = htons(port);
        else reinterpret_cast<sockaddr_in6*>(&target)->sin6_port = htons(port);
        media.open(target.ss_family, SOCK_DGRAM);
        if (connect(media.fd, reinterpret_cast<sockaddr*>(&target), length))
            throw std::runtime_error("Could not open the Cast media connection.");

        auto start = Clock::now(), last_ping = start, last_control = start, last_picture_ack = start;
        auto last_video_feedback = start, last_recovery = start;
        Clock::time_point first_picture{};
        status = State::WaitingForVideo;
        request_keyframe = true;
        while (!stopping) {
            Frame frame;
            {
                std::unique_lock<std::mutex> lock(mutex);
                if (queue.empty()) wake.wait_for(lock, 12ms);
                if (!queue.empty()) {
                    frame = std::move(queue.front());
                    queue.pop_front();
                    queued -= frame.bytes.size();
                }
            }
            if (stopping) break;
            auto now = Clock::now();
            if (!frame.bytes.empty()) {
                auto& track = frame.video ? pictures : sound;
                if (track.window_full()) {
                    if (frame.video && !track.resume_at_idr) request_keyframe = true;
                    track.resume_at_idr = frame.video;
                }
                if (frame.video && !pictures.next_id) first_picture = now;
                if (!track.window_full() && (!track.resume_at_idr || frame.keyframe)) {
                    track.resume_at_idr = false;
                    track.submit(media.fd, std::move(frame), start);
                }
            }
            uint8_t feedback[1500];
            for (int i = 0; i < 8; ++i) {
                auto size = recv(media.fd, feedback, sizeof(feedback), 0);
                if (size <= 0) break;
                bool video_feedback = false;
                if (handle_feedback(media.fd, pictures, sound, feedback, size, video_feedback)) {
                    status = State::Playing;
                    last_picture_ack = now;
                }
                if (video_feedback) last_video_feedback = now;
            }
            for (auto* track : {&pictures, &sound})
                if (now - track->last_report >= 250ms) track->report(media.fd);
            for (Message message; control.read(message);) {
                auto event = control.type(message);
                last_control = now;
                if (message.name == connection_ns && event == "CLOSE" && message.source == destination)
                    throw std::runtime_error("Cast receiver disconnected.");
            }
            if (now - last_ping >= 3s) {
                control.send(platform, heartbeat_ns, {{"type", "PING"}});
                last_ping = now;
            }
            bool video_recent = Clock::now() - pictures.last_capture < 1s || pictures.window_full();
            if (status == State::Playing && video_recent && now - last_picture_ack > 3s &&
                now - last_recovery > 3s) {
                request_keyframe = true;
                last_recovery = now;
            }
            if (now - last_control > 12s ||
                (status == State::WaitingForVideo && first_picture != Clock::time_point{} && now - first_picture > 8s) ||
                (status == State::Playing && video_recent &&
                    (now - last_video_feedback > 10s || now - last_picture_ack > 25s)))
                throw std::runtime_error("Cast receiver stopped acknowledging video.");
        }
    }

    bool handle_feedback(int fd, Track& video, Track& audio, const uint8_t* data, size_t size,
                         bool& video_feedback) {
        bool acknowledged = false;
        for (; size >= 4; ) {
            size_t length = (get16(data + 2) + 1) * 4;
            if ((data[0] & 0xc0) != 0x80 || length > size) break;
            if (length >= 12 && data[1] == 206) {
                uint32_t source = get32(data + 4), target = get32(data + 8);
                Track* track = target == video.ssrc && source == video.peer_ssrc ? &video :
                    target == audio.ssrc && source == audio.peer_ssrc ? &audio : nullptr;
                if (track == &video && (data[0] & 31) == 1) request_keyframe = true;
                if (track && length >= 20 && (data[0] & 31) == 15 && !std::memcmp(data + 12, "CAST", 4)) {
                    if (track == &video) video_feedback = true;
                    if (track->acknowledge(data[16]) && track == &video) {
                        acknowledged = true;
                        if (video.resume_at_idr) request_keyframe = true;
                    }
                    size_t budget = 120;
                    for (size_t i = 0; i < data[17] && 24 + i * 4 <= length && budget; ++i) {
                        auto* field = data + 20 + i * 4;
                        auto* frame = track->find(field[0]);
                        if (!frame) continue;
                        uint16_t packet = get16(field + 1);
                        if (packet == 0xffff) {
                            size_t count = track->packet_count(*frame);
                            while (budget && frame->retry_cursor < count) {
                                track->packet(fd, *frame, frame->retry_cursor++);
                                --budget;
                            }
                            if (frame->retry_cursor == count) frame->retry_cursor = 0;
                        } else {
                            track->packet(fd, *frame, packet);
                            --budget;
                            for (unsigned bit = 0; bit < 8 && budget; ++bit) {
                                if (!(field[3] & (1 << bit))) continue;
                                track->packet(fd, *frame, packet + 1 + bit);
                                --budget;
                            }
                        }
                    }
                }
            }
            data += length;
            size -= length;
        }
        return acknowledged;
    }
};

CastSender::CastSender(const sockaddr_storage& address, socklen_t size)
    : transport_(new Transport(address, size)) {}
CastSender::~CastSender() = default;
void CastSender::stop() { transport_->stop(); }
CastSender::State CastSender::state() const { return transport_->status; }
void CastSender::seed_video_config(const uint8_t* data, size_t size) {
    std::lock_guard<std::mutex> lock(transport_->mutex);
    inspect_h264(data, size, transport_->config);
}
bool CastSender::needs_keyframe() { return transport_->request_keyframe.exchange(false); }
std::string CastSender::error() const {
    std::lock_guard<std::mutex> lock(transport_->mutex);
    return transport_->failure;
}
void CastSender::video(const uint8_t* data, size_t size, uint32_t rtp_timestamp) {
    transport_->push(data, size, rtp_timestamp, true);
}
void CastSender::audio(const uint8_t* data, size_t size, uint32_t rtp_timestamp) {
    transport_->push(data, size, rtp_timestamp, false);
}
}
