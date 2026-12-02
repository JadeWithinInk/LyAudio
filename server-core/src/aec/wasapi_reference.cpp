#define NOMINMAX
#include <windows.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <wil/com.h>
#include <wil/resource.h>
#include <wil/result.h>

#include "aec/echo_filter.hpp"
#include "aec/lyaudio_aec.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>

namespace {
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
constexpr auto reference_tail = 900ms;
constexpr std::array<int16_t, 480> silence{};

std::wstring endpoint_id(const char* name)
{
    if (!name || !*name || std::strcmp(name, "default") == 0) return {};
    const auto count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, nullptr, 0);
    if (!count) throw std::invalid_argument("Invalid UTF-8 playback endpoint");
    std::wstring id(count, L'\0');
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, id.data(), count)) {
        throw std::invalid_argument("Invalid UTF-8 playback endpoint");
    }
    id.resize(count - 1);
    return id;
}

wil::unique_handle make_event(BOOL manual)
{
    wil::unique_handle event(CreateEventW(nullptr, manual, FALSE, nullptr));
    THROW_LAST_ERROR_IF_NULL(event.get());
    return event;
}

wil::com_ptr<IMMDevice> selected_device(IMMDeviceEnumerator* enumerator, const std::wstring& id)
{
    wil::com_ptr<IMMDevice> device;
    if (id.empty()) {
        THROW_IF_FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, device.put()));
    } else {
        THROW_IF_FAILED(enumerator->GetDevice(id.c_str(), device.put()));
        EDataFlow flow;
        THROW_IF_FAILED(device.query<IMMEndpoint>()->GetDataFlow(&flow));
        THROW_HR_IF(E_INVALIDARG, flow != eRender);
    }
    return device;
}

std::wstring device_id(IMMDevice* device)
{
    wil::unique_cotaskmem_string id;
    THROW_IF_FAILED(device->GetId(wil::out_param(id)));
    return id.get();
}

class ReferenceCapture {
public:
    explicit ReferenceCapture(std::wstring id)
        : requested_id_(std::move(id)), stop_(make_event(TRUE)), worker_([this] { run(); })
    {
    }

    ~ReferenceCapture()
    {
        SetEvent(stop_.get());
        worker_.join();
    }

    void reset()
    {
        std::scoped_lock lock(mutex_);
        clear_reference();
    }

    int process(int16_t* samples)
    {
        std::scoped_lock lock(mutex_);
        if (!available_) return -1;
        if (!has_signal_) return 0;
        if (Clock::now() - last_signal_ >= reference_tail) {
            clear_reference();
            return 0;
        }
        std::array<int16_t, 480> frame;
        std::copy_n(samples, frame.size(), frame.begin());
        if (!filter_.process(frame.data())) return 0;
        std::copy(frame.begin(), frame.end(), samples);
        return 1;
    }

private:
    void clear_reference()
    {
        has_signal_ = false;
        filter_.reset();
    }

    void pad_until(Clock::time_point until)
    {
        if (!has_signal_) return;
        if (Clock::now() - last_signal_ >= reference_tail) {
            clear_reference();
            return;
        }
        while (reference_end_ + 10ms <= until) {
            filter_.push_reference(silence.data(), silence.size());
            reference_end_ += 10ms;
            quiet_ = true;
        }
    }

    void accept(const BYTE* raw, UINT32 count, DWORD flags)
    {
        std::scoped_lock lock(mutex_);
        const auto now = Clock::now();
        const auto duration = std::chrono::microseconds(uint64_t(count) * 1000000 / 48000);
        const auto* samples = reinterpret_cast<const int16_t*>(raw);
        const bool zero_buffer = !samples || (flags & AUDCLNT_BUFFERFLAGS_SILENT);
        const bool signal = !zero_buffer &&
            std::any_of(samples, samples + count, [](int16_t value) { return value != 0; });

        if (has_signal_ && (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) && signal && !quiet_) {
            clear_reference();
        }
        if (has_signal_ && now - reference_end_ > duration + 20ms) {
            pad_until(now - duration);
        }
        if (signal) {
            has_signal_ = true;
            last_signal_ = now;
        }
        if (!has_signal_) return;

        quiet_ = !signal;
        if (zero_buffer) {
            while (count > 0) {
                const auto chunk = (std::min)(size_t(count), silence.size());
                filter_.push_reference(silence.data(), chunk);
                count -= static_cast<UINT32>(chunk);
            }
        } else {
            filter_.push_reference(samples, count);
        }
        reference_end_ = now;
    }

    void stream()
    {
        auto enumerator = wil::CoCreateInstance<MMDeviceEnumerator, IMMDeviceEnumerator>();
        auto device = selected_device(enumerator.get(), requested_id_);
        const auto actual_id = device_id(device.get());
        wil::com_ptr<IAudioClient> client;
        THROW_IF_FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, client.put_void()));
        WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, 48000, 96000, 2, 16, 0};
        constexpr DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                                AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
        THROW_IF_FAILED(client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 400000, 0, &format, nullptr));
        auto ready = make_event(FALSE);
        THROW_IF_FAILED(client->SetEventHandle(ready.get()));
        wil::com_ptr<IAudioCaptureClient> capture;
        THROW_IF_FAILED(client->GetService(IID_PPV_ARGS(capture.put())));
        THROW_IF_FAILED(client->Start());
        {
            std::scoped_lock lock(mutex_);
            available_ = true;
        }
        HANDLE events[] = {stop_.get(), ready.get()};
        auto next_check = Clock::now() + 500ms;
        for (;;) {
            const auto reason = WaitForMultipleObjects(2, events, FALSE, 10);
            if (reason == WAIT_OBJECT_0) return;
            THROW_LAST_ERROR_IF(reason == WAIT_FAILED);
            if (Clock::now() >= next_check) {
                DWORD state;
                THROW_IF_FAILED(device->GetState(&state));
                if (state != DEVICE_STATE_ACTIVE) return;
                if (requested_id_.empty() && device_id(selected_device(enumerator.get(), {}).get()) != actual_id) {
                    return;
                }
                next_check = Clock::now() + 500ms;
            }
            UINT32 pending = 0;
            THROW_IF_FAILED(capture->GetNextPacketSize(&pending));
            if (!pending) {
                std::scoped_lock lock(mutex_);
                pad_until(Clock::now() - 20ms);
            }
            while (pending && WaitForSingleObject(stop_.get(), 0) == WAIT_TIMEOUT) {
                BYTE* data = nullptr;
                UINT32 frames = 0;
                DWORD packet_flags = 0;
                const auto hr = capture->GetBuffer(&data, &frames, &packet_flags, nullptr, nullptr);
                THROW_IF_FAILED(hr);
                if (hr == AUDCLNT_S_BUFFER_EMPTY) break;
                accept(data, frames, packet_flags);
                THROW_IF_FAILED(capture->ReleaseBuffer(frames));
                THROW_IF_FAILED(capture->GetNextPacketSize(&pending));
            }
        }
    }

    void run() noexcept
    {
        try {
            auto com = wil::CoInitializeEx(COINIT_MULTITHREADED);
            while (WaitForSingleObject(stop_.get(), 0) == WAIT_TIMEOUT) {
                try {
                    stream();
                } catch (const wil::ResultException&) {
                    // Endpoints may be offline or invalidated while the phone is streaming.
                }
                {
                    std::scoped_lock lock(mutex_);
                    available_ = false;
                    if (has_signal_) clear_reference();
                }
                if (WaitForSingleObject(stop_.get(), 500) != WAIT_TIMEOUT) break;
            }
        } catch (...) {
            std::scoped_lock lock(mutex_);
            available_ = false;
        }
    }

    std::wstring requested_id_;
    wil::unique_handle stop_;
    std::mutex mutex_;
    lyaudio::EchoFilter filter_;
    bool available_ = false;
    bool has_signal_ = false;
    bool quiet_ = true;
    Clock::time_point reference_end_{};
    Clock::time_point last_signal_{};
    std::thread worker_;
};

void set_error(char* buffer, size_t capacity, const char* message)
{
    if (!buffer || !capacity) return;
    const auto length = (std::min)(capacity - 1, std::strlen(message));
    std::memcpy(buffer, message, length);
    buffer[length] = 0;
}
}

void* __cdecl lyaec_open(const char* endpoint_utf8, char* error, size_t capacity)
{
    set_error(error, capacity, "");
    try {
        return new ReferenceCapture(endpoint_id(endpoint_utf8));
    } catch (const std::exception& e) {
        set_error(error, capacity, e.what());
    } catch (...) {
        set_error(error, capacity, "Could not start the playback reference");
    }
    return nullptr;
}

int __cdecl lyaec_process(void* context, int16_t* inout480)
{
    if (!context || !inout480) return -1;
    try {
        return static_cast<ReferenceCapture*>(context)->process(inout480);
    } catch (...) {
        return -1;
    }
}

void __cdecl lyaec_reset(void* context)
{
    if (context) {
        try {
            static_cast<ReferenceCapture*>(context)->reset();
        } catch (...) {
        }
    }
}

void __cdecl lyaec_close(void* context)
{
    delete static_cast<ReferenceCapture*>(context);
}
