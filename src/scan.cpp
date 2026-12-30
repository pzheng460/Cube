#include "cube/scan.hpp"

#include <bit>
#include <cstdint>

#if !defined(CUBE_FORCE_SCALAR) && defined(__aarch64__) && !defined(__AARCH64EB__)
#include <arm_neon.h>
#elif !defined(CUBE_FORCE_SCALAR) && defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
#include <immintrin.h>
#endif

namespace cube {

std::size_t ascii_prefix_scalar(std::string_view bytes) noexcept {
    std::size_t i = 0;
    while (i < bytes.size() && static_cast<unsigned char>(bytes[i] - 0x20) < 95) ++i;
    return i;
}

#if !defined(CUBE_FORCE_SCALAR) && defined(__aarch64__) && !defined(__AARCH64EB__)

const char* scan_backend() noexcept { return "NEON"; }

std::size_t ascii_prefix(std::string_view bytes) noexcept {
    const auto* data = reinterpret_cast<const std::uint8_t*>(bytes.data());
    std::size_t i = 0;
    auto bad = [](const std::uint8_t* p) {
        // Unsigned underflow puts C0 alongside DEL and all high bytes.
        const auto biased = vsubq_u8(vld1q_u8(p), vdupq_n_u8(0x20));
        return vcgeq_u8(biased, vdupq_n_u8(95));
    };
    auto mask = [](uint8x16_t lanes) {
        // Pack the two 8-bit predicates in each lane to two 4-bit nibbles.
        const auto packed = vshrn_n_u16(vreinterpretq_u16_u8(lanes), 4);
        return vget_lane_u64(vreinterpret_u64_u8(packed), 0);
    };
    // Short spans are common next to escape codes and mixed UTF-8.
    if (bytes.size() >= 16) {
        if (auto first = mask(bad(data))) return std::countr_zero(first) / 4;
        i = 16;
    }
    // Combine four vectors per conditional branch for uninterrupted text.
    // Revisit the first non-ASCII block with a 16-byte stride to locate it.
    for (; bytes.size() - i >= 64; i += 64) {
        const auto a = vorrq_u8(bad(data + i), bad(data + i + 16));
        const auto b = vorrq_u8(bad(data + i + 32), bad(data + i + 48));
        if (mask(vorrq_u8(a, b))) break;
    }
    for (; bytes.size() - i >= 16; i += 16) {
        if (auto m = mask(bad(data + i))) return i + std::countr_zero(m) / 4;
    }
    return i + ascii_prefix_scalar(bytes.substr(i));
}

#elif !defined(CUBE_FORCE_SCALAR) && defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))

namespace {

std::size_t scan_sse2(std::string_view bytes) noexcept {
    std::size_t i = 0;
    for (; bytes.size() - i >= 16; i += 16) {
        const auto v = _mm_loadu_si128(reinterpret_cast<const __m128i*>(bytes.data() + i));
        const auto bad = _mm_or_si128(_mm_cmpgt_epi8(_mm_set1_epi8(32), v),
                                     _mm_cmpeq_epi8(v, _mm_set1_epi8(127)));
        const unsigned mask = _mm_movemask_epi8(bad);
        if (mask) return i + std::countr_zero(mask);
    }
    return i + ascii_prefix_scalar(bytes.substr(i));
}

__attribute__((target("avx2")))
std::size_t scan_avx2(std::string_view bytes) noexcept {
    std::size_t i = 0;
    for (; bytes.size() - i >= 32; i += 32) {
        const auto v = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(bytes.data() + i));
        const auto bad = _mm256_or_si256(_mm256_cmpgt_epi8(_mm256_set1_epi8(32), v),
                                        _mm256_cmpeq_epi8(v, _mm256_set1_epi8(127)));
        const unsigned mask = _mm256_movemask_epi8(bad);
        if (mask) return i + std::countr_zero(mask);
    }
    return i + scan_sse2(bytes.substr(i));
}

using Scanner = std::size_t (*)(std::string_view) noexcept;
Scanner scanner() noexcept {
    static const Scanner selected = __builtin_cpu_supports("avx2") ? scan_avx2 : scan_sse2;
    return selected;
}

} // namespace

const char* scan_backend() noexcept { return scanner() == scan_avx2 ? "AVX2" : "SSE2"; }

std::size_t ascii_prefix(std::string_view bytes) noexcept { return scanner()(bytes); }

#else

const char* scan_backend() noexcept { return "scalar"; }

std::size_t ascii_prefix(std::string_view bytes) noexcept { return ascii_prefix_scalar(bytes); }

#endif

} // namespace cube
