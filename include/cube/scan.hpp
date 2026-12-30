#pragma once

#include <cstddef>
#include <string_view>

namespace cube {

// Count consecutive printable ASCII bytes (0x20..0x7e). The input need not be
// aligned or padded. Bytes with the high bit set enter the UTF-8 decoder.
[[nodiscard]] std::size_t ascii_prefix(std::string_view bytes) noexcept;
[[nodiscard]] std::size_t ascii_prefix_scalar(std::string_view bytes) noexcept;
[[nodiscard]] const char* scan_backend() noexcept;

} // namespace cube
