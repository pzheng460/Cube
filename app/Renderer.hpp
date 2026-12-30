#pragma once

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "Frame.hpp"
#include <memory>

namespace cube {
inline constexpr int padding = 12;

class Renderer {
public:
    // Siblings can reuse immutable Metal pipeline state on the same device.
    explicit Renderer(id<MTLDevice> device, const Renderer* sibling = nullptr);
    ~Renderer();
    bool ready() const;
    bool canSubmit() const;
    void setFont(double points, double scale, const std::string& font = {}, double lineHeight = 1.0);
    void setTheme(const Palette& palette, int shape, double opacity);
    double cellWidth() const;
    double cellHeight() const;
    // Nonblocking if the GPU is behind. Drawables are presented by the command
    // buffer. A texture without a drawable can be used for offscreen testing.
    id<MTLCommandBuffer> draw(const Frame&, id<MTLTexture>, id<CAMetalDrawable> = nil);
    // Row version numbers are local to each terminal grid.
    void invalidateRows();
    int uploadedRows() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};
} // namespace cube
