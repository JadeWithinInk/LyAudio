#include "config.h"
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

using string = std::string;

int main(int argc, char* argv[])
{
    const bool desktop_session = argc > 1 && std::string_view(argv[1]) == "start";
    const bool desktop_devices = argc == 2 && std::string_view(argv[1]) == "devices";
    if (desktop_session || desktop_devices) {
        argv[1] = argv[0];
        ++argv;
        --argc;
    }
    auto default_address = network_manager::get_default_address();

    std::string help_string = "Example:\n";
    help_string += fmt::format("  {} -b\n", AUDIO_SHARE_BIN_NAME);
    help_string += fmt::format("  {} --bind={}\n", AUDIO_SHARE_BIN_NAME, default_address.empty() ? "192.168.3.2": default_address);
    help_string += fmt::format("  {} --bind={} --encoding=f32 --channels=2 --sample-rate=48000\n", AUDIO_SHARE_BIN_NAME, default_address.empty() ? "192.168.3.2": default_address);
    help_string += fmt::format("  {} -l\n", AUDIO_SHARE_BIN_NAME);
    help_string += fmt::format("  {} --list-encoding\n", AUDIO_SHARE_BIN_NAME);
    cxxopts::Options options(AUDIO_SHARE_BIN_NAME, help_string);
    auto bind_value = cxxopts::value<string>();
    if (!desktop_session) bind_value->implicit_value(default_address);

    // clang-format off
    options.add_options()
        ("h,help", "Print usage")
        ("l,list-endpoint", "List available endpoints")
        ("list-endpoint-json", "List available playback endpoints as UTF-8 JSON")
        ("events", "Write newline-delimited JSON session events to stdout and diagnostics to stderr")
        ("events-json", "Write desktop session events as newline-delimited JSON")
        ("stop-on-stdin-close", "Stop when the parent closes standard input")
        ("b,bind", "The server bind address. If not set, will use default", bind_value, "[host][:<port>]")
        ("e,endpoint", "Specify the endpoint id. If not set or set \"default\", will use default", cxxopts::value<string>()->default_value("default"), "[endpoint]")
        ("encoding", "Specify the capture encoding. If not set or set \"default\", will use default", cxxopts::value<audio_manager::encoding_t>()->default_value("default"), "[encoding]")
        ("list-encoding", "List available encoding")
        ("channels", "Specify the capture channels. If not set or set \"0\", will use default", cxxopts::value<int>()->default_value("0"), "[channels]")
        ("sample-rate", "Specify the capture sample rate(Hz). If not set or set \"0\", will use default. The common values are 44100, 48000, etc.", cxxopts::value<int>()->default_value("0"), "[sample_rate]")
        ("V,verbose", "Set log level to \"trace\"")
        ("v,version", "Show version")
        ;
    // clang-format on

    try {
        auto result = options.parse(argc, argv);
        if (result.count("help")) {
            std::cout << options.help();
            return EXIT_SUCCESS;
        }

        if (result.count("version")) {
            fmt::println("{}\nversion: {}\nurl: {}\n", AUDIO_SHARE_BIN_NAME, AUDIO_SHARE_VERSION, AUDIO_SHARE_HOMEPAGE);
            return EXIT_SUCCESS;
        }

        const bool json_endpoints = desktop_devices || result.count("list-endpoint-json");
        const bool desktop_events = result.count("events-json");
        const bool events = desktop_events || result.count("events");
        if (json_endpoints || events) {
            spdlog::set_default_logger(spdlog::stderr_logger_mt("sender"));
        }
        if (result.count("verbose")) {
            spdlog::set_level(spdlog::level::trace);
        }

        if (result.count("list-endpoint") || json_endpoints) {
            auto audio_manager = std::make_shared<class audio_manager>();
            auto endpoint_list = audio_manager->get_endpoint_list();
            auto default_endpoint = audio_manager->get_default_endpoint();
            if (json_endpoints) {
                auto endpoints = nlohmann::json::array();
                for (const auto& [id, name] : endpoint_list) {
                    endpoints.push_back({{"id", id}, {"name", name}, {"isDefault", id == default_endpoint}});
                }
                std::cout << endpoints.dump() << std::endl;
                return EXIT_SUCCESS;
            }
            auto s = fmt::format("endpoint list:\n");
            for (auto&& [id, name] : endpoint_list) {
                s += fmt::format("\t{} id: {:4} name: {}\n", (id == default_endpoint ? '*' : ' '), id, name);
            }
            s += fmt::format("total: {}\n", endpoint_list.size());
            std::cout << s;
            return EXIT_SUCCESS;
        }

        if (result.count("list-encoding")) {
            std::vector<std::pair<string, string>> array = {
                { "default", "Default encoding" },
                { "f32", "32 bit floating-point PCM" },
                { "s8", "8 bit integer PCM" },
                { "s16", "16 bit integer PCM" },
                { "s24", "24 bit integer PCM" },
                { "s32", "32 bit integer PCM" },
            };
            fmt::println("encoding list:");
            for(auto&& e : array) {
                fmt::println("\t{}\t\t{}", e.first, e.second);
            }
            return EXIT_SUCCESS;
        }

        if (result.count("bind")) {
            auto s = result["bind"].as<string>();
            size_t pos = s.find(':');
            string host = s.substr(0, pos);
            uint16_t port;
            if (pos == string::npos) {
                port = 65530;
            } else {
                const auto text = s.substr(pos + 1);
                const auto value = std::stoul(text);
                if (text.find_first_not_of("0123456789") != string::npos || value > 65535) {
                    throw std::invalid_argument("Invalid bind port");
                }
                port = static_cast<uint16_t>(value);
            }

            auto audio_manager = std::make_shared<class audio_manager>();

            audio_manager::capture_config capture_config;

            capture_config.endpoint_id = result["endpoint"].as<string>();
            capture_config.encoding = result["encoding"].as<audio_manager::encoding_t>();
            capture_config.channels = result["channels"].as<int>();
            capture_config.sample_rate = result["sample-rate"].as<int>();

            network_manager::event_callback on_event;
            if (events) {
                on_event = [desktop_events](const char* event, const string& address, uint16_t port) {
                    if (desktop_events) {
                        auto data = nlohmann::json{{"event", event}};
                        if (std::string_view(event) == "listening") {
                            data["event"] = "ready";
                            data["address"] = fmt::format("{}:{}", address, port);
                        } else {
                            data["peer"] = fmt::format("{}:{}", address, port);
                        }
                        std::cout << data.dump() << std::endl;
                        return;
                    }
                    const char* key = std::string_view(event) == "listening" ? "host" : "address";
                    std::cout << nlohmann::json{{"event", event}, {key, address}, {"port", port}}.dump() << std::endl;
                };
            }
            auto network_manager = std::make_shared<class network_manager>(audio_manager, on_event);

            network_manager->start_server(host, port, capture_config);
            if (result.count("stop-on-stdin-close")) {
                std::thread([io = network_manager->_ioc] {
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
            network_manager->wait_server();
            network_manager->stop_server();
            return audio_manager->capture_failed() ? EXIT_FAILURE : EXIT_SUCCESS;
        }

        // no arg
        std::cerr << options.help();
        if (desktop_session) return EXIT_FAILURE;
    } catch (const cxxopts::exceptions::exception& e) {
        std::cerr << e.what() << '\n'
                  << options.help();
        return EXIT_FAILURE;
    } catch (const std::exception& ec) {
        std::cerr << ec.what() << '\n';
        return EXIT_FAILURE;
    }
}
