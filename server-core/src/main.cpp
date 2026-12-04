#include "audio_manager.hpp"
#include "network_manager.hpp"
#include <cxxopts.hpp>
#include <iostream>
#include <nlohmann/json.hpp>
#include <spdlog/sinks/stdout_sinks.h>
#include <spdlog/spdlog.h>
#ifndef _WIN32
#include <unistd.h>
#endif

int main(int argc, char* argv[])
{
    try {
        spdlog::set_default_logger(spdlog::stderr_logger_mt("sender"));
        if (argc == 2 && std::string_view(argv[1]) == "devices") {
            audio_manager audio;
            const auto selected = audio.get_default_endpoint();
            auto devices = nlohmann::json::array();
            for (const auto& [id, name] : audio.get_endpoint_list()) {
                devices.push_back({{"id", id}, {"name", name}, {"isDefault", id == selected}});
            }
            std::cout << devices.dump() << std::endl;
            return EXIT_SUCCESS;
        }
        if (argc < 2 || std::string_view(argv[1]) != "start") {
            std::cerr << "Expected devices or start --bind <IPv4:port>\n";
            return EXIT_FAILURE;
        }
        cxxopts::Options options("start");
        options.add_options()
            ("bind", "IPv4 address and port", cxxopts::value<std::string>())
            ("endpoint", "Playback endpoint ID", cxxopts::value<std::string>()->default_value("default"))
            ("events-json", "Emit JSON events")
            ("stop-on-stdin-close", "Stop when the parent closes stdin");
        const auto args = options.parse(argc - 1, argv + 1);
        const auto bind = args["bind"].as<std::string>();
        const auto pos = bind.find(':');
        if (pos == std::string::npos) throw std::invalid_argument("--bind needs IPv4:port");
        const auto host = bind.substr(0, pos);
        const auto port_text = bind.substr(pos + 1);
        const auto port = std::stoul(port_text);
        if (port_text.find_first_not_of("0123456789") != std::string::npos || port > 65535) {
            throw std::invalid_argument("Invalid bind port");
        }
        auto audio = std::make_shared<audio_manager>();
        audio_manager::capture_config config;
        config.endpoint_id = args["endpoint"].as<std::string>();
        network_manager::event_callback callback;
        if (args.count("events-json")) {
            callback = [](const char* event, const std::string& address, uint16_t port) {
                const auto peer = fmt::format("{}:{}", address, port);
                const auto message = std::string_view(event) == "listening"
                    ? nlohmann::json{{"event", "ready"}, {"address", peer}}
                    : nlohmann::json{{"event", event}, {"peer", peer}};
                std::cout << message.dump() << std::endl;
            };
        }
        auto server = std::make_shared<network_manager>(audio, callback);
        server->start_server(host, static_cast<uint16_t>(port), config);
        if (args.count("stop-on-stdin-close")) {
            std::thread([io = server->_ioc] {
                char buffer[256];
#ifdef _WIN32
                DWORD count;
                const auto input = GetStdHandle(STD_INPUT_HANDLE);
                while (ReadFile(input, buffer, sizeof(buffer), &count, nullptr) && count) {}
#else
                while (read(STDIN_FILENO, buffer, sizeof(buffer)) > 0) {}
#endif
                io->stop();
            }).detach();
        }
        server->wait_server();
        server->stop_server();
        return audio->capture_failed() ? EXIT_FAILURE : EXIT_SUCCESS;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return EXIT_FAILURE;
    }
}
