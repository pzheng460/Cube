#pragma once

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace cube {

// Reads literal Host names only. Never evaluates Match, commands or credentials.
std::vector<std::string> sshAliases(const std::filesystem::path& home);

// Case insensitive subsequence match. A negative result means no match.
int paletteScore(std::string_view label, std::string_view query);

} // namespace cube
