#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>

namespace lyaudio {

class EchoFilter {
public:
    EchoFilter();
    ~EchoFilter();

    EchoFilter(const EchoFilter&) = delete;
    EchoFilter& operator=(const EchoFilter&) = delete;

    void push_reference(const std::int16_t* samples, std::size_t count);
    bool process(std::int16_t* near480);
    void reset();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}
