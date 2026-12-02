#include "network_manager.hpp"

#include <stdexcept>

detail::audio_manager_impl::audio_manager_impl() = default;
detail::audio_manager_impl::~audio_manager_impl() = default;

audio_manager::endpoint_list_t audio_manager::get_endpoint_list()
{
    return {{"test-endpoint", "Test speaker"}};
}

std::string audio_manager::get_default_endpoint()
{
    return "test-endpoint";
}

void audio_manager::do_loopback_recording(std::shared_ptr<network_manager>,
                                         const capture_config&, const std::function<void()>& on_started)
{
    on_started();
    throw std::runtime_error("capture endpoint removed");
}
