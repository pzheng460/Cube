#pragma once
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>

namespace cube {

// Private local protocol. Preserve argv boundaries, including empty strings.
// No shell evaluation and no interpretation of text from a terminal stream.
struct ShellRequest {
    std::string cwd, agent, path;
    std::vector<std::string> args;
    static constexpr uint32_t limit=32*1024;
    static constexpr uint8_t accepted=1, passthrough=0;

    std::string pack() const {
        if (!cwd.starts_with('/') || args.empty() || args.size()>128) return {};
        std::string data(sizeof(uint32_t),0);
        auto add=[&](const std::string& field) {
            if (field.size()>=limit-data.size() || field.contains('\0')) return false;
            data.append(field);
            data.push_back('\0');
            return true;
        };
        if (!add(cwd) || !add(agent) || !add(path)) return {};
        for (const auto& arg:args) if (!add(arg)) return {};
        uint32_t size=uint32_t(data.size());
        std::memcpy(data.data(),&size,sizeof size);
        return data;
    }
    static uint32_t length(std::string_view data) {
        uint32_t size=0;
        if (data.size()>=sizeof size) std::memcpy(&size,data.data(),sizeof size);
        return size;
    }
    bool unpack(std::string_view data) {
        if (data.size()<=sizeof(uint32_t) || data.size()>limit || data.size()!=length(data)) return false;
        data.remove_prefix(sizeof(uint32_t));
        auto field=[&](std::string& value) {
            auto i=data.find('\0');
            if (i==data.npos) return false;
            value=data.substr(0,i);
            data.remove_prefix(i+1);
            return true;
        };
        if (!field(cwd) || !cwd.starts_with('/') || !field(agent) || !field(path)) return false;
        args.clear();
        while (!data.empty()) {
            if (args.size()>=128 || !field(args.emplace_back())) return false;
        }
        return !args.empty();
    }
};

} // namespace cube
