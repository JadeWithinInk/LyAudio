#include "audio_manager.hpp"
#include "network_manager.hpp"
#include <future>
#include <spdlog/spdlog.h>

audio_manager::audio_manager()
{
    _format = std::make_unique<AudioFormat>();
}

audio_manager::~audio_manager() = default;

void audio_manager::start_loopback_recording(std::shared_ptr<network_manager> network_manager, const capture_config& config)
{
    _stopped = false;
    _capture_failed = false;
    std::promise<void> startup;
    auto result = startup.get_future();
    _record_thread = std::thread([network_manager, config, self = shared_from_this(), startup = std::move(startup)]() mutable {
        bool started = false;
        try {
            self->do_loopback_recording(network_manager, config, [&] {
                started = true;
                startup.set_value();
            });
        } catch (const std::exception& error) {
            if (!started) {
                startup.set_exception(std::current_exception());
            } else {
                self->_capture_failed = true;
                network_manager->_ioc->stop();
            }
            spdlog::error("Audio capture stopped: {}", error.what());
        }
    });
    result.get();
}

void audio_manager::stop()
{
    _stopped = true;
    if (_record_thread.joinable()) {
        _record_thread.join();
    }
}

std::string audio_manager::get_format_binary()
{
    return _format->SerializeAsString();
}
