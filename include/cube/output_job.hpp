#pragma once

#include "pty.hpp"

namespace cube {

// Single owner, no controlling terminal. The worker delivers stdout only
// after a successful exit within 10 seconds and 16 MiB. Other exits deliver
// an empty string. A failed start returns false with errno and no callback.
class OutputJob {
public:
    OutputJob();
    ~OutputJob();
    OutputJob(const OutputJob&) = delete;
    OutputJob& operator=(const OutputJob&) = delete;

    bool start(const char* const* argv, const char* directory, const SSHEnvironment* env,
               std::function<void(std::string)> completion);

    // Owner thread only. Cancel any pending callback and join the worker.
    // Call after completion as well before starting a new job.
    void stop();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace cube
