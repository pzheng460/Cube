#include "SSHHosts.hpp"

#include <algorithm>
#include <cerrno>
#include <fcntl.h>
#include <fnmatch.h>
#include <glob.h>
#include <set>
#include <sys/stat.h>
#include <unistd.h>

namespace cube {
namespace {

std::string lower(std::string_view s) {
    std::string out(s);
    for (auto& c : out) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    return out;
}

std::vector<std::string> words(std::string_view line) {
    std::vector<std::string> out;
    std::string token;
    char quote = 0;
    bool slash = false;
    for (char c : line) {
        if (slash) {
            token += c;
            slash = false;
        } else if (c == '\\') slash = true;
        else if (quote) {
            if (c == quote) quote = 0;
            else token += c;
        } else if (c == '"' || c == '\'') quote = c;
        else if (c == '#') break;
        else if (c == ' ' || c == '\t' || c == '\r' ||
                 (c == '=' && (out.empty() || (out.size() == 1 && token.empty())))) {
            if (!token.empty()) out.emplace_back(std::move(token));
            token.clear();
            if (out.size() > 256) return {};
        } else token += c;
    }
    if (quote || slash) return {};
    if (!token.empty()) out.emplace_back(std::move(token));
    return out;
}

class Reader {
    const std::filesystem::path& home;
    std::set<std::pair<dev_t,ino_t>> seen;
    std::set<std::string> names;
    std::vector<std::string> aliases;
    size_t bytes = 4 * 1024 * 1024;
    int files = 128, patterns = 256;

    void host(const std::vector<std::string>& fields) {
        std::vector<std::string> exclude;
        for (const auto& word : fields)
            if (word.starts_with('!')) exclude.push_back(lower(std::string_view(word).substr(1)));
        for (size_t i = 1; i < fields.size() && aliases.size() < 4096; ++i) {
            const auto& name = fields[i];
            if (name.empty() || name.starts_with('-') || name.size() > 255 ||
                name.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
                                       "0123456789-.@_:+%") != std::string::npos) continue;
            auto key = lower(name);
            if (std::any_of(exclude.begin(), exclude.end(), [&](const std::string& p) {
                return fnmatch(p.c_str(), key.c_str(), 0) == 0;
            })) continue;
            if (names.insert(key).second) aliases.push_back(name);
        }
    }

    void include(std::string_view arg, int depth) {
        if (depth >= 12 || !files || !patterns || arg.empty()) return;
        --patterns;
        // OpenSSH resolves relative user includes against ~/.ssh even in nested files.
        auto path = arg.starts_with("~/") ? home / arg.substr(2) : home / ".ssh" / arg;
        if (path.native().find_first_of("*?[") == std::string::npos) {
            readFile(path, depth + 1);
            return;
        }
        glob_t matches{};
        int flags = GLOB_NOESCAPE;
#ifdef GLOB_LIMIT
        flags |= GLOB_LIMIT;
#endif
        int rc = glob(path.c_str(), flags, nullptr, &matches);
        if (!rc) {
            for (size_t i = 0; i < matches.gl_pathc && files; ++i)
                readFile(matches.gl_pathv[i], depth + 1);
        }
        globfree(&matches);
    }

    void readFile(const std::filesystem::path& path, int depth) {
        if (!files || !bytes) return;
        --files;
        int fd = open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd == -1) return;
        struct stat s{};
        std::string data;
        if (!fstat(fd, &s) && S_ISREG(s.st_mode) && s.st_size > 0 && s.st_size <= 1024 * 1024 &&
            size_t(s.st_size) <= bytes && seen.emplace(s.st_dev, s.st_ino).second) {
            data.resize(size_t(s.st_size));
            bytes -= data.size();
            size_t n = 0;
            while (n < data.size()) {
                ssize_t count = read(fd, data.data() + n, data.size() - n);
                if (count < 0 && errno == EINTR) continue;
                if (count <= 0) break;
                n += size_t(count);
            }
            data.resize(n);
        }
        close(fd);
        std::string_view rest(data);
        while (!rest.empty() && aliases.size() < 4096) {
            auto line = rest.substr(0, rest.find('\n'));
            rest.remove_prefix(std::min(rest.size(), line.size() + 1));
            if (line.size() > 8192 || line.find('\0') != std::string_view::npos) continue;
            auto fields = words(line);
            if (fields.size() < 2) continue;
            auto keyword = lower(fields[0]);
            if (keyword == "host") host(fields);
            if (keyword == "include")
                for (size_t i = 1; i < fields.size(); ++i) include(fields[i], depth);
        }
    }

public:
    explicit Reader(const std::filesystem::path& h) : home(h) {}
    std::vector<std::string> run() {
        if (home.is_absolute()) readFile(home / ".ssh/config", 0);
        return std::move(aliases);
    }
};
} // namespace

std::vector<std::string> sshAliases(const std::filesystem::path& home) {
    return Reader(home).run();
}

int paletteScore(std::string_view label, std::string_view query) {
    if (query.empty()) return 0;
    if (query.size() > label.size()) return -1;
    auto target = lower(label), term = lower(query);
    if (target == term) return 10000;
    if (target.starts_with(term)) return 8000;
    if (auto at = target.find(term); at != std::string::npos)
        return 6000 - int(std::min(at, size_t{999}));
    size_t pos = 0;
    int score = 100;
    for (char c : term) {
        auto hit = target.find(c, pos);
        if (hit == std::string::npos) return -1;
        if (hit == pos) score += 5;
        if (!hit || std::string_view(" -_.@/").find(target[hit - 1]) != std::string_view::npos)
            score += 8;
        pos = hit + 1;
    }
    return std::min(score, 4999);
}

} // namespace cube
