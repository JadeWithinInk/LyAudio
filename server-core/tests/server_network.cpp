#include "network_manager.hpp"

#include <iostream>
#include <stdexcept>
#include <string_view>

using namespace std::chrono_literals;
namespace ip = asio::ip;

static std::atomic_int capture_starts = 0;
static constexpr std::array<char, 4> pcm{1, 2, 3, 4};

detail::audio_manager_impl::audio_manager_impl() = default;
detail::audio_manager_impl::~audio_manager_impl() = default;

void audio_manager::do_loopback_recording(std::shared_ptr<network_manager> network, const capture_config& config,
                                         const std::function<void()>& on_started)
{
    ++capture_starts;
    if (config.endpoint_id == "missing") {
        throw std::runtime_error("missing test endpoint");
    }
    on_started();
    while (!_stopped) {
        network->broadcast_audio_data(pcm.data(), pcm.size(), 2);
        std::this_thread::sleep_for(10ms);
    }
}

static void require(bool condition, const char* message)
{
    if (!condition) {
        throw std::runtime_error(message);
    }
}

static void check_client(asio::io_context& io, const ip::udp::endpoint& audio)
{
    ip::udp::socket phone(io, ip::udp::endpoint(audio.address(), 0));
    ip::udp::endpoint discovery(audio.address(), 65528);
    std::string_view oversized = "ASDISC01junk";
    phone.send_to(asio::buffer(oversized), discovery);
    phone.send_to(asio::buffer(oversized), audio);
    phone.send_to(asio::buffer(std::string_view("ASDISC01")), discovery);

    std::array<char, 32> data;
    ip::udp::endpoint sender;
    auto size = phone.receive_from(asio::buffer(data), sender);
    require(sender == audio && std::string_view(data.data(), size) == "ASHERE01", "incorrect discovery response");

    ip::tcp::socket control(io);
    control.connect({sender.address(), sender.port()});
    int32_t start_play = 2;
    asio::write(control, asio::buffer(&start_play, sizeof(start_play)));
    std::array<int32_t, 2> ack{};
    asio::read(control, asio::buffer(ack));
    require(ack[0] == start_play && ack[1] > 0, "legacy start-play command failed");
    phone.send_to(asio::buffer(&ack[1], sizeof(ack[1])), audio);
    size = phone.receive_from(asio::buffer(data), sender);
    require(sender == audio && size == pcm.size() && std::equal(pcm.begin(), pcm.end(), data.begin()),
            "registered legacy client did not receive PCM");
}

int main()
{
    auto audio = std::make_shared<audio_manager>();
    auto network = std::make_shared<network_manager>(audio);
    try {
        asio::io_context io;
        const auto loopback = ip::address_v4::loopback();
        ip::udp::socket occupied(io, ip::udp::endpoint(loopback, 0));
        const auto endpoint = occupied.local_endpoint();
        try {
            network->start_server(loopback.to_string(), endpoint.port(), {});
        } catch (const std::system_error&) {
        }
        require(!network->is_running() && capture_starts == 0, "UDP conflict left a partial server");
        occupied.close();

        audio_manager::capture_config invalid;
        invalid.endpoint_id = "missing";
        bool reported = false;
        try {
            network->start_server(loopback.to_string(), endpoint.port(), invalid);
        } catch (const std::runtime_error& error) {
            reported = std::string_view(error.what()) == "missing test endpoint";
        }
        require(reported && !network->is_running(), "capture error did not reach the caller or release the server");

        for (int round = 0; round < 3; ++round) {
            network->start_server("0.0.0.0", endpoint.port(), {});
            check_client(io, endpoint);
            network->stop_server();
            network->stop_server();
            require(!network->is_running(), "server still running after stop");
        }
        require(capture_starts == 4, "unexpected capture starts");
    } catch (const std::exception& error) {
        network->stop_server();
        std::cerr << error.what() << '\n';
        return 1;
    }
}
