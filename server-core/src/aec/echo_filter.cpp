#include "echo_filter.hpp"

#include <speex/speex_echo.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <mutex>
#include <stdexcept>

namespace lyaudio {
namespace {
constexpr int rate = 48000;
constexpr int frame = 480;
constexpr int tail = frame * 12;
constexpr int window = frame * 6;
constexpr int stride = 12;
constexpr int search_range = frame * 72;
constexpr int snapshot_size = search_range + window;
constexpr int history_size = 65536;
constexpr int search_interval = 5;
constexpr int margin = frame / 2;
using Index = std::int64_t;
using Pcm = std::int16_t;

void signature(const Pcm* src, int groups, float* dst) {
    int previous = 0;
    for (int i = 0; i < groups; ++i) {
        int sum = 0;
        for (int j = 0; j < stride; ++j) sum += *src++;
        dst[i] = static_cast<float>(sum - previous * 0.65);
        previous = sum;
    }
}

double energy(const Pcm* data, int count) {
    double sum = 0;
    for (int i = 0; i < count; ++i) sum += static_cast<double>(data[i]) * data[i];
    return sum;
}
}

struct EchoFilter::Impl {
    std::unique_ptr<SpeexEchoState, decltype(&speex_echo_state_destroy)> speex{
        speex_echo_state_init(frame, tail), speex_echo_state_destroy};
    std::mutex playback_mutex;
    std::mutex capture_mutex;
    std::array<Pcm, history_size> history{};
    std::array<Pcm, window> mic{};
    std::array<Pcm, snapshot_size> snapshot{};
    std::array<float, snapshot_size / stride> far_features{};
    std::array<float, window / stride> mic_features{};
    std::array<float, search_range / stride + 1> scores{};
    Index far_end = 0;
    Index near_end = 0;
    Index previous_far_end = 0;
    double offset = 0;
    double desired_offset = 0;
    double path_offset = 0;
    double candidate = 0;
    Index last_match = 0;
    Index last_candidate = 0;
    int candidate_votes = 0;
    int look_again = 0;
    int starved = 0;
    int quiet = 0;
    bool locked = false;

    Impl() {
        if (!speex) throw std::bad_alloc();
        int hz = rate;
        if (speex_echo_ctl(speex.get(), SPEEX_ECHO_SET_SAMPLING_RATE, &hz) != 0)
            throw std::runtime_error("Cannot configure echo canceller");
    }

    void read(Index start, Pcm* out, int count) const {
        const int pos = static_cast<int>(start % history_size);
        const int first = std::min(count, history_size - pos);
        std::copy_n(history.data() + pos, first, out);
        std::copy_n(history.data(), count - first, out + first);
    }

    void forget() {
        if (locked) speex_echo_state_reset(speex.get());
        locked = false;
        candidate_votes = 0;
        quiet = 0;
        look_again = 0;
    }

    // The reference must lead the estimated direct echo so that the adaptive
    // filter can also represent early reflections preceding the strongest path.
    void observe(double estimate, Index end) {
        if (locked && std::abs(estimate - path_offset) < stride) {
            last_match = near_end;
            const double delta = estimate - path_offset;
            path_offset += delta * 0.4;
            desired_offset += delta * 0.4;
            candidate_votes = 0;
            return;
        }
        if (candidate_votes == 0 || near_end - last_candidate > rate / 5 || std::abs(estimate - candidate) > stride * 4) {
            candidate = estimate;
            last_candidate = near_end;
            candidate_votes = 1;
            return;
        }
        speex_echo_state_reset(speex.get());
        path_offset = estimate;
        last_match = near_end;
        offset = desired_offset = std::min(estimate + margin, static_cast<double>(end - near_end - 1));
        candidate_votes = 0;
        locked = true;
        quiet = 0;
    }

    void search() {
        Index end;
        Index start;
        int count;
        {
            std::lock_guard lock(playback_mutex);
            end = far_end;
            start = std::max<Index>(0, end - snapshot_size);
            start += (stride - start % stride) % stride;
            count = static_cast<int>(end - start);
            if (count < window) return;
            read(start, snapshot.data(), count);
        }
        const int groups = count / stride;
        constexpr int width = window / stride;
        signature(snapshot.data(), groups, far_features.data());
        signature(mic.data(), width, mic_features.data());
        double mic_power = 0;
        for (int j = 1; j < width; ++j) mic_power += static_cast<double>(mic_features[j]) * mic_features[j];
        if (mic_power < width * 1000.0) return;

        int best = 0;
        const int positions = groups - width + 1;
        for (int i = 0; i < positions; ++i) {
            double dot = 0, power = 0;
            for (int j = 1; j < width; ++j) {
                const double x = far_features[i + j];
                dot += x * mic_features[j];
                power += x * x;
            }
            scores[i] = power < width * 1000.0 ? 0.0f
                : static_cast<float>(std::abs(dot) / std::sqrt(power * mic_power));
            if (scores[i] > scores[best]) best = i;
        }
        if (locked) {
            const int predicted = static_cast<int>(std::lround((near_end - window + path_offset - start) / stride));
            for (int i = std::max(0, predicted - 1); i <= std::min(positions - 1, predicted + 1); ++i) {
                if (scores[i] > 0.39f) last_match = near_end;
            }
        }
        if (scores[best] < 0.43f) return;
        for (int i = 0; i < positions; ++i) {
            if (std::abs(i - best) > 12 && scores[i] > scores[best] * 0.91f) return;
        }

        int index = best * stride;
        double highest = 0;
        const double near_power = energy(mic.data(), window);
        const int begin = std::max(0, index - stride);
        const int finish = std::min(count - window, index + stride);
        std::array<double, stride * 2 + 1> fine{};
        for (int i = begin; i <= finish; ++i) {
            double dot = 0, power = 0;
            for (int j = 0; j < window; ++j) {
                const double x = snapshot[i + j];
                dot += x * mic[j];
                power += x * x;
            }
            const double score = power > 0 && near_power > 0 ? std::abs(dot) / std::sqrt(power * near_power) : 0;
            fine[i - begin] = score;
            if (score > highest) { highest = score; index = i; }
        }
        if (highest > 0.32) {
            double fraction = 0;
            if (index > begin && index < finish) {
                const int j = index - begin;
                const double curvature = 2 * fine[j] - fine[j - 1] - fine[j + 1];
                if (curvature > 0) fraction = (fine[j + 1] - fine[j - 1]) / (2 * curvature);
            }
            observe(static_cast<double>(start + index - (near_end - window)) + fraction, end);
        }
    }

    bool process(Pcm* input) {
        std::lock_guard lock(capture_mutex);
        std::move(mic.begin() + frame, mic.end(), mic.begin());
        std::copy_n(input, frame, mic.end() - frame);
        near_end += frame;
        Index end;
        {
            std::lock_guard guard(playback_mutex);
            end = far_end;
        }
        starved = previous_far_end == end ? std::min(starved + 1, 10) : 0;
        previous_far_end = end;
        if (starved >= 10) { forget(); return false; }
        if (near_end >= window && --look_again <= 0) {
            look_again = search_interval;
            search();
        }
        if (!locked) return false;

        std::array<Pcm, frame> render;
        const double step = std::clamp(desired_offset - offset, -0.30, 0.30) / frame;
        const Index base = near_end - frame;
        const Index first = static_cast<Index>(std::floor(std::min(offset, offset + frame * step)));
        const Index last = static_cast<Index>(std::floor(std::max(offset, offset + frame * step))) + frame;
        std::array<Pcm, frame + 2> samples;
        bool available;
        {
            std::lock_guard guard(playback_mutex);
            available = base + first >= std::max<Index>(0, far_end - history_size) && base + last < far_end;
            if (available) read(base + first, samples.data(), static_cast<int>(last - first + 1));
        }
        if (!available) { forget(); return false; }
        for (int i = 0; i < frame; ++i) {
            const double position = offset - static_cast<double>(first) + i * step + i;
            const int j = static_cast<int>(position);
            render[i] = static_cast<Pcm>(std::lround(samples[j] + (samples[j + 1] - samples[j]) * (position - j)));
        }
        offset += frame * step;
        quiet = energy(render.data(), frame) < frame * 9.0 ? std::min(quiet + 1, tail / frame) : 0;
        if (quiet >= tail / frame) {
            last_match = near_end;
            return false;
        }
        if (near_end - last_match >= rate * 3 / 4) { forget(); return false; }
        std::array<Pcm, frame> cleaned;
        speex_echo_cancellation(speex.get(), input, render.data(), cleaned.data());
        if (energy(cleaned.data(), frame) > energy(input, frame) * 1.05) return false;
        std::copy(cleaned.begin(), cleaned.end(), input);
        return true;
    }
};

EchoFilter::EchoFilter() : impl_(std::make_unique<Impl>()) {}
EchoFilter::~EchoFilter() = default;

void EchoFilter::push_reference(const Pcm* samples, std::size_t count) {
    auto& s = *impl_;
    std::lock_guard guard(s.playback_mutex);
    while (count > 0) {
        const auto pos = static_cast<std::size_t>(s.far_end % history_size);
        const auto n = std::min(count, history_size - pos);
        std::copy_n(samples, n, s.history.data() + pos);
        samples += n;
        count -= n;
        s.far_end += static_cast<Index>(n);
    }
}

bool EchoFilter::process(Pcm* input) { return impl_->process(input); }

void EchoFilter::reset() {
    auto& s = *impl_;
    std::lock_guard capture(s.capture_mutex);
    std::lock_guard playback(s.playback_mutex);
    s.forget();
    s.far_end = s.near_end = s.previous_far_end = 0;
    s.starved = 0;
}

}
