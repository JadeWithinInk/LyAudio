#include "aec/echo_filter.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <vector>

namespace {
constexpr int rate = 48000;
constexpr int frame = 480;
using Pcm = std::int16_t;

Pcm pcm(double x) { return static_cast<Pcm>(std::clamp(std::round(x), -32768.0, 32767.0)); }
double db(double ratio) { return 10.0 * std::log10(std::max(1e-12, ratio)); }

std::vector<Pcm> speech(int length, std::uint32_t seed, double pitch) {
    std::vector<Pcm> result(length);
    double low = 0, slower = 0, phase = 0;
    for (int i = 0; i < length; ++i) {
        const double t = static_cast<double>(i) / rate;
        seed = 1664525u * seed + 1013904223u;
        const double noise = static_cast<double>(seed) / 2147483648.0 - 1.0;
        low += 0.36 * (noise - low);
        slower += 0.075 * (low - slower);
        phase += (pitch + 27.0 * std::sin(t * 6.13) + 11.0 * std::sin(t * 3.41)) * 6.283185307 / rate;
        const double syllable = 0.25 + 0.75 * std::pow(std::sin(t * (pitch / 13.0) + 0.7 * std::sin(t * 4.7)), 2.0);
        const double voiced = std::sin(phase) + 0.47 * std::sin(phase * 3) + 0.22 * std::sin(phase * 7);
        result[i] = pcm(syllable * (18000.0 * (low - slower) + 2300.0 * voiced));
    }
    return result;
}

double room(const std::vector<Pcm>& far, int i, int delay) {
    const auto tap = [&](int lag) { const int at = i - delay - lag; return at < 0 ? 0 : far[at]; };
    return 0.53 * tap(0) - 0.21 * tap(319) + 0.14 * tap(941) + 0.08 * tap(1769) - 0.04 * tap(2737);
}

struct Metrics {
    double input_error = 0, output_error = 0, near_power = 0, projection = 0;
    int frames = 0, active = 0;
    void sample(Pcm input, Pcm output, Pcm wanted) {
        input_error += std::pow(double(input) - wanted, 2);
        output_error += std::pow(double(output) - wanted, 2);
        near_power += double(wanted) * wanted;
        projection += double(output) * wanted;
    }
    double improvement() const { return db(input_error / std::max(1.0, output_error)); }
    double gain() const { return projection / std::max(1.0, near_power); }
    double snr() const { return db(near_power / std::max(1.0, output_error)); }
};

void check(bool ok, const char* message) { if (!ok) throw std::runtime_error(message); }

void verify_audio() {
    constexpr int seconds = 19;
    const auto far = speech(rate * (seconds + 1), 0x91493cfu, 164.3);
    const auto near = speech(static_cast<int>(far.size()), 0x14bd32u, 209.7);
    lyaudio::EchoFilter filter;
    int delivered = 0;
    Metrics echo, talk, changed, independent;
    std::array<Pcm, frame> input{}, output{}, wanted{};
    constexpr int jitter[] = {0, 211, 490, -180, -378, 195, -130, 501, 250, -175, 0};
    for (int f = 0; f < seconds * 100; ++f) {
        const int end = (f + 1) * frame + jitter[f % 11];
        while (delivered < end) {
            const int count = std::min(257, end - delivered);
            filter.push_reference(far.data() + delivered, count);
            delivered += count;
        }
        for (int n = 0; n < frame; ++n) {
            const int i = f * frame + n;
            wanted[n] = (f >= 500 && f < 950) || f >= 1550 ? near[i] : 0;
            input[n] = pcm(wanted[n] + (f < 1550 ? room(far, i, f < 1000 ? 7273 : 11147) : 0));
        }
        output = input;
        const bool active = filter.process(output.data());
        Metrics* metric = nullptr;
        if (f >= 250 && f < 500) metric = &echo;
        if (f >= 520 && f < 940) metric = &talk;
        if (f >= 1250 && f < 1550) metric = &changed;
        if (f >= 1650) metric = &independent;
        if (metric) {
            ++metric->frames;
            metric->active += active;
            for (int n = 0; n < frame; ++n) metric->sample(input[n], output[n], wanted[n]);
        }
    }
    std::cout << std::fixed << std::setprecision(2)
              << "Echo-only ERLE " << echo.improvement() << " dB, active " << echo.active << "/" << echo.frames
              << "; double-talk improvement " << talk.improvement() << " dB, near gain " << talk.gain()
              << ", output SNR " << talk.snr() << " dB; delay-change ERLE " << changed.improvement()
              << " dB; independent near gain " << independent.gain() << ", processed "
              << independent.active << "/" << independent.frames << " frames\n";
    check(echo.improvement() >= 15.0 && changed.improvement() >= 15.0, "insufficient echo attenuation");
    check(talk.improvement() >= 6 && talk.gain() > 0.90 && talk.gain() < 1.10, "double-talk degradation");
    check(independent.output_error == 0, "unrelated voice must return to exact bypass");

    for (int i = 0; i < 30; ++i) {
        output = input;
        const bool active = filter.process(output.data());
        if (i >= 10) check(!active && output == input, "reference loss must bypass");
    }
    filter.reset();
    for (int f = 0; f < 200; ++f) {
        if (f > 50) filter.push_reference(far.data() + f * frame, frame);
        std::copy_n(near.data() + f * frame, frame, input.begin());
        output = input;
        check(!filter.process(output.data()) && output == input, "uncorrelated or absent reference must bypass");
    }
}

void verify_drift_and_recovery() {
    const auto far = speech(rate * 15, 0x832a91u, 185.3);
    lyaudio::EchoFilter filter;
    std::array<Pcm, frame> input, output;
    Metrics drift, recovered;
    for (int f = 0; f < 1500; ++f) {
        const bool lost = f >= 700 && f < 735;
        if (!lost) filter.push_reference(far.data() + f * frame, frame);
        for (int n = 0; n < frame; ++n) {
            const int i = f * frame + n;
            const double delay = 8485.25 + i * 0.00010;
            const int samples = static_cast<int>(delay);
            const double fraction = delay - samples;
            input[n] = pcm(room(far, i, samples) * (1 - fraction) + room(far, i, samples + 1) * fraction);
        }
        output = input;
        const bool active = filter.process(output.data());
        if (f >= 710 && lost) check(!active && output == input, "stale reference leaked into near speech");
        Metrics* metric = nullptr;
        if (f >= 300 && f < 700) metric = &drift;
        if (f >= 1035) metric = &recovered;
        if (metric)
            for (int n = 0; n < frame; ++n) metric->sample(input[n], output[n], 0);
    }
    std::cout << "100 ppm drift ERLE " << drift.improvement()
              << " dB; after 350 ms reference loss " << recovered.improvement() << " dB\n";
    check(drift.improvement() >= 10 && recovered.improvement() >= 10, "clock drift / restart attenuation");
}

void verify_sentence_pause() {
    auto far = speech(8 * rate, 0x8321u, 157.5);
    const auto near = speech(8 * rate, 0xaf95u, 209.2);
    std::fill(far.begin() + 4 * rate, far.begin() + 6 * rate, Pcm{0});
    constexpr int lag = 7104;
    lyaudio::EchoFilter filter;
    Metrics onset;
    std::array<Pcm, frame> input, output;
    for (int f = 0; f < 700; ++f) {
        filter.push_reference(far.data() + f * frame, frame);
        for (int n = 0; n < frame; ++n) {
            const int i = f * frame + n;
            input[n] = pcm(room(far, i, lag) + (f >= 400 ? near[i] * 0.45 : 0.0));
        }
        output = input;
        const bool active = filter.process(output.data());
        if (f >= 450 && f < 600) check(!active && input == output, "speech must bypass a silent reference");
        if (f >= 616 && f < 635)
            for (int n = 0; n < frame; ++n) onset.sample(input[n], output[n], pcm(near[f * frame + n] * 0.45));
    }
    std::cout << "First 190 ms of double-talk after a sentence pause: " << onset.improvement() << " dB improvement\n";
    check(onset.improvement() > 8, "relearning the same room leaked the next sentence");
}
}

int main() {
    try { verify_audio(); verify_drift_and_recovery(); verify_sentence_pause(); }
    catch (const std::exception& e) { std::cerr << e.what() << '\n'; return 1; }
}
