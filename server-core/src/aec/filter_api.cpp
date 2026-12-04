#include "echo_filter.hpp"

using lyaudio::EchoFilter;

extern "C" {
__declspec(dllexport) EchoFilter* lyaec_filter_create() noexcept {
    try { return new EchoFilter(); } catch (...) { return nullptr; }
}

__declspec(dllexport) void lyaec_filter_push(EchoFilter* filter, const int16_t* samples, size_t count) noexcept {
    filter->push_reference(samples, count);
}

__declspec(dllexport) int lyaec_filter_process(EchoFilter* filter, int16_t* samples) noexcept {
    return filter->process(samples) ? 1 : 0;
}

__declspec(dllexport) void lyaec_filter_reset(EchoFilter* filter) noexcept {
    filter->reset();
}

__declspec(dllexport) void lyaec_filter_destroy(EchoFilter* filter) noexcept {
    delete filter;
}
}
