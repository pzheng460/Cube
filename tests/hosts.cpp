#include "SSHHosts.hpp"

#include <algorithm>
#include <cassert>
#include <filesystem>
#include <fstream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

using namespace cube;
namespace fs = std::filesystem;

int main() {
    char tmp[] = "/tmp/cube-ssh-hosts-XXXXXX";
    const char* dir = mkdtemp(tmp);
    assert(dir);
    fs::path home = dir, ssh = home / ".ssh";
    assert(sshAliases(home).empty());
    fs::create_directories(ssh / "group a");
    std::ofstream(ssh / "config") << R"(
# Host commented
   hOsT= one TWO "quoted" 'single' !except *.wild ?dont -oDanger
Host duplicate DUPLICATE
Host special excluded !excl*
Host "broken
Host   "one" # extended
HostName hidden.example.org
Include "group a/*.conf" ~/extra ~/more\ hosts
Match exec "touch )" << (home / "unwanted").string() << R"("
  User ignore
Host final
)";
    std::ofstream(ssh / "group a/a.conf") << "Host nested\nInclude config foo\n";
    std::ofstream(ssh / "group a/ignored") << "Host invisible\n";
    std::ofstream(ssh / "group a/b.conf") << "Host other\nInclude \"group a/*.conf\"\n";
    std::ofstream(ssh / "foo") << "Host relative\n";
    std::ofstream(home / "extra") << "Host one ipv6:alias\nInclude ~/loop fifo oversized\n";
    fs::create_symlink(home / "extra", home / "loop");
    std::ofstream(home / "more hosts") << "Host more\n";
    std::ofstream(ssh / "oversized").seekp(8 * 1024 * 1024) << "Host large\n";
    assert(mkfifo((ssh / "fifo").c_str(), 0600) == 0);
    auto hosts = sshAliases(home);
    std::vector<std::string> expected{"one", "TWO", "quoted", "single", "duplicate", "special",
        "nested", "relative", "other", "ipv6:alias", "more", "final"};
    std::sort(expected.begin(), expected.end());
    std::sort(hosts.begin(), hosts.end());
    assert(hosts == expected);
    assert(!fs::exists(home / "unwanted"));

    for (int n = 0; n < 60; ++n) {
        auto name = n ? std::to_string(n) : "config";
        std::ofstream(ssh / name) << "Host host" << n << "\nInclude " << n + 1 << '\n';
    }
    auto limited = sshAliases(home);
    assert(limited.size() >= 5 && limited.size() <= 20);
    fs::remove_all(home);

    assert(paletteScore("Split Right", "sPr") >= 0);
    assert(paletteScore("Split Right", "right") > paletteScore("Rightmost Node", "rhn"));
    assert(paletteScore("prod", "prod") > paletteScore("prod-west", "prod"));
    assert(paletteScore("prod-east", "prod") > paletteScore("app.prod", "prod"));
    assert(paletteScore("SSH", "ssh") == paletteScore("ssh", "SSH"));
    assert(paletteScore("SSH", "shx") < 0 && paletteScore("SSH", "") >= 0);
}
