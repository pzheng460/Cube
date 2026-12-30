#pragma once

#import <AppKit/AppKit.h>
#include <cube/screen.hpp>
#include <algorithm>
#include <string>

namespace cube::mouse {

inline NSString* const fileType = @"dev.cube.terminal.paths";

inline bool singleLine(NSString* text) {
    return [text isKindOfClass:NSString.class] && text.length && text.length <= 1024*1024 &&
        [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound &&
        [text rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound;
}

inline NSString* quotedPaths(NSArray<NSString*>* paths) {
    if (![paths isKindOfClass:NSArray.class] || !paths.count || paths.count > 4096) return nil;
    NSMutableString* result = [NSMutableString string];
    for (NSString* path in paths) {
        if (!singleLine(path)) return nil;
        if (result.length) [result appendString:@" "];
        [result appendFormat:@"'%@'", [path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
        if (result.length > 1024*1024) return nil;
    }
    return result;
}

inline NSURL* webURL(NSString* text) {
    if (!singleLine(text) || [text containsString:@"\\"]) return nil;
    NSURLComponents* parts = [NSURLComponents componentsWithString:text];
    if (!parts.host.length || parts.user || parts.password) return nil;
    NSString* scheme = parts.scheme.lowercaseString;
    return [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"] ? parts.URL : nil;
}

// Scan only the token under the pointer. A physical line break is traversable
// solely when the terminal marked it as a soft wrap. Never trust OSC text.
inline NSURL* link(const Screen& screen, int x, int y) {
    const int w = screen.cols(), history = screen.history();
    if (x < 0 || x >= w || y < -history || y >= screen.rows()) return nil;
    if (x && !screen.row(y).text[x]) --x;
    const int index = (y + history)*w + x, limit = (screen.rows()+history)*w;
    auto cell = [&](int i) { return screen.row(i/w-history).text[i%w]; };
    auto boundary = [&](int i) { return i%w == 0 && !screen.row(i/w-history-1).wrapped; };
    auto delimiter = [](char32_t c) {
        return c && (c <= U' ' || c == 127 || c == U'<' || c == U'>' || c == U'"' ||
                     c == U'\'' || c == U'`' || c == U'|' || c == 0x3000 || c == 0xa0);
    };
    if (delimiter(cell(index))) return nil;
    int start = index;
    while (start > 0 && !boundary(start) && !delimiter(cell(start-1))) {
        --start;
        if (index-start >= 4096) return nil;
    }
    std::u32string token;
    size_t clicked = 0;
    for (int i = start; i < limit && (i == start || !boundary(i)); ++i) {
        if (delimiter(cell(i))) break;
        if (i-start >= 4096 || token.size() >= 4096) return nil;
        if (i == index) clicked = token.size();
        if (char32_t cp = cell(i)) {
            token += cp;
            if (screen.row(i/w-history).has_combining) token += screen.combining(i%w, i/w-history);
        }
    }
    // Accept surrounding prose and Markdown punctuation without stripping
    // balanced parentheses that are part of an actual URL path.
    auto begin = token.find(U"://");
    if (begin == token.npos) return nil;
    while (begin && ((token[begin-1] >= 'a' && token[begin-1] <= 'z') ||
                     (token[begin-1] >= 'A' && token[begin-1] <= 'Z'))) --begin;
    if (begin && std::u32string_view(U"([{=").find(token[begin-1]) == token.npos) return nil;
    std::u32string_view url(token);
    url.remove_prefix(begin);
    int parens = 0, brackets = 0;
    for (size_t i = 0; i < url.size(); ++i) {
        if (url[i] == '(') ++parens;
        if (url[i] == '[') ++brackets;
        if ((url[i] == ')' && --parens < 0) || (url[i] == ']' && --brackets < 0) || url[i] == '}') {
            url = url.substr(0, i);
            break;
        }
    }
    while (!url.empty() && std::u32string_view(U".,;:!?").find(url.back()) != url.npos)
        url.remove_suffix(1);
    if (clicked < begin || clicked >= begin + url.size()) return nil;
    return webURL([[NSString alloc] initWithBytes:url.data() length:url.size()*sizeof(char32_t)
                                         encoding:NSUTF32LittleEndianStringEncoding]);
}

inline CGRect thumb(NSSize size, int rows, int history, int offset) {
    const double h = std::min(size.height, std::max(24., size.height*rows/(history + rows)));
    return CGRectMake(size.width - 7, (size.height-h)*(1.-double(offset)/history), 4, h);
}

} // namespace cube::mouse
