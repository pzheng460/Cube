#import "Renderer.hpp"
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>

#include <array>
#include <cmath>
#include <unordered_map>

namespace cube {
namespace {
constexpr int minAtlasSide = 512, maxAtlasSide = 2048;
constexpr uint32_t hasInk = 256, colorInk = 512;
constexpr const char* source =
#include "Cells.metal.inc"
;
struct GPUCell { uint32_t atlas, fg, bg, flags; };
struct Uniforms {
    uint32_t width, height, cellW, cellH, pad, cols, rows, base;
    int32_t cursor, shape, focused, selStart, selEnd;
    uint32_t thickness;
    uint32_t cursorColor, cursorText, selection, selectionText, clearColor;
};
static_assert(sizeof(GPUCell) == 16 && sizeof(Uniforms) == 76);
struct Slot {
    id<MTLBuffer> cells;
    id<MTLCommandBuffer> last;
    std::vector<uint64_t> versions;
    int cols = 0;
};
struct Tile { uint32_t origin = 0, flags = 0; };
unsigned fontIndex(uint16_t flags) {
    return bool(flags & Bold) + 2*bool(flags & Italic);
}

// One staging buffer can hold many glyphs. Blits and draws use the same queue,
// so a new atlas entry cannot be sampled until its bitmap has been uploaded.
struct Upload {
    id<MTLCommandBuffer> command;
    id<MTLBlitCommandEncoder> blit;
    id<MTLBuffer> staging;
    size_t offset = 0;
    void copy(CGContextRef bitmap, id<MTLTexture> dest, int x, int y, int w, int h) {
        if (!blit) blit = [command blitCommandEncoder];
        size_t pitch = (w * 4 + 255) & ~size_t(255);
        size_t length = pitch * h;
        if (!staging || offset + length > staging.length) {
            staging = [dest.device newBufferWithLength:std::max<size_t>(length, 256*1024)
                                              options:MTLResourceStorageModeShared];
            offset = 0;
        }
        auto* pixels = static_cast<uint8_t*>(CGBitmapContextGetData(bitmap));
        auto* target = static_cast<uint8_t*>(staging.contents) + offset;
        for (int line = 0; line < h; ++line)
            memcpy(target + line*pitch, pixels + line*CGBitmapContextGetBytesPerRow(bitmap), w*4);
        [blit copyFromBuffer:staging sourceOffset:offset sourceBytesPerRow:pitch
         sourceBytesPerImage:length sourceSize:MTLSizeMake(w,h,1)
         toTexture:dest destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(x,y,0)];
        offset += length;
    }
};

// Draw the light box characters used for tmux pane dividers up to the
// exact cell edges. Font line spacing would otherwise leave visible gaps.
Tile boxDrawing(char32_t cp) {
    constexpr uint32_t left=1,right=2,up=4,down=8,box=1024;
    switch (cp) {
        case U'─': return {left|right,box};
        case U'│': return {up|down,box};
        case U'┌': return {right|down,box};
        case U'┐': return {left|down,box};
        case U'└': return {right|up,box};
        case U'┘': return {left|up,box};
        case U'├': return {right|up|down,box};
        case U'┤': return {left|up|down,box};
        case U'┬': return {left|right|down,box};
        case U'┴': return {left|right|up,box};
        case U'┼': return {left|right|up|down,box};
        default: return {};
    }
}

uint32_t dim(uint32_t c) {
    return ((c & 0xfefefe) >> 1) + ((c & 0xfcfcfc) >> 2);
}

uint32_t premultiply(uint32_t rgb,double opacity) {
    const auto a=uint32_t(std::lround(255*std::clamp(opacity,0.,1.)));
    auto channel=[a](uint32_t v) { return ((v&255)*a+127)/255; };
    return (a<<24) | (channel(rgb>>16)<<16) | (channel(rgb>>8)<<8) | channel(rgb);
}
} // namespace

struct Renderer::Impl {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> library;
    id<MTLRenderPipelineState> pipeline, transparentPipeline;
    id<MTLTexture> atlas;
    std::array<Slot,3> slots{};
    unsigned currentSlot = 0;
    int atlasSide = minAtlasSide;
    int uploaded = 0;
    int cellW = 0, cellH = 0, baseline = 0;
    double scale = 0, points = 0, lineHeight = 1;
    std::string fontName;
    Palette palette;
    uint32_t background = 0xff000000 | default_background;
    int shape = 1;
    NSFont* fonts[4]{};
    CGContextRef bitmap = nullptr;
    int penX = 0, penY = 0;
    std::array<Tile,512> ascii{};
    std::unordered_map<std::u32string,Tile> others;
    bool full = false;

    Impl(id<MTLDevice> gpu, const Impl* sibling) : device(gpu) {
        if (!device) return;
        queue = [device newCommandQueue];
        if (sibling && sibling->device == gpu && sibling->pipeline) {
            library = sibling->library;
            pipeline = sibling->pipeline;
            transparentPipeline = sibling->transparentPipeline;
            return;
        }
        NSError* error = nil;
        library = [device newLibraryWithSource:[NSString stringWithUTF8String:source]
                                       options:nil error:&error];
        if (!library) { NSLog(@"Metal library error %@", error); return; }
        pipeline = makePipeline(@"cellFragment");
    }

    id<MTLRenderPipelineState> makePipeline(NSString* fragment) {
        NSError* error = nil;
        auto desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"cellVertex"];
        desc.fragmentFunction = [library newFunctionWithName:fragment];
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        auto state = [device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) NSLog(@"Metal pipeline error %@", error);
        return state;
    }

    ~Impl() { if (bitmap) CGContextRelease(bitmap); }

    bool resetAtlas(int side) {
        auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                   width:side height:side mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageShaderRead;
        auto replacement = [device newTextureWithDescriptor:d];
        if (!replacement) return false;
        atlas = replacement;
        atlasSide = side;
        penX = penY = 0;
        full = false;
        ascii.fill({});
        others.clear();
        for (auto& slot : slots) slot.versions.clear();
        return true;
    }

    void configure(double pt, double ratio, const std::string& name, double height) {
        if (pt == points && scale == ratio && name == fontName && height == lineHeight && bitmap) return;
        points = pt;
        scale = ratio;
        fontName = name;
        lineHeight = height;
        // Honor a PostScript font name, then prefer an installed mono font
        // that covers the private-use glyphs in common shell prompts.
        NSString* preferred = name.empty() ? NSProcessInfo.processInfo.environment[@"CUBE_FONT"]
                                          : [NSString stringWithUTF8String:name.c_str()];
        fonts[0] = (preferred.length ? [NSFont fontWithName:preferred size:points*scale] : nil) ?:
                   [NSFont fontWithName:@"HackNFM-Regular" size:points*scale] ?:
                   [NSFont fontWithName:@"MesloLGS-NF-Regular" size:points*scale] ?:
                   [NSFont fontWithName:@"Menlo" size:points*scale] ?:
                   [NSFont monospacedSystemFontOfSize:points*scale weight:NSFontWeightRegular];
        for (unsigned i = 1; i < 4; ++i) {
            NSFontTraitMask traits = ((i&1) ? NSBoldFontMask : 0) | ((i&2) ? NSItalicFontMask : 0);
            fonts[i] = [NSFontManager.sharedFontManager convertFont:fonts[0] toHaveTrait:traits] ?: fonts[0];
        }
        cellW = std::clamp(int(ceil([@"M" sizeWithAttributes:@{NSFontAttributeName: fonts[0]}].width)),
                           1,maxAtlasSide/2);
        double ascent = fonts[0].ascender, descent = -fonts[0].descender;
        double baseHeight = ceil(std::max(ascent+descent, points*scale*1.34));
        cellH = std::clamp(int(round(baseHeight*height)),1,maxAtlasSide);
        baseline = int(round((cellH-ascent-descent)*.5+descent));
        if (bitmap) CGContextRelease(bitmap);
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        bitmap = CGBitmapContextCreate(nullptr,cellW*2,cellH,8,0,space,
                                      kCGImageAlphaPremultipliedLast | CGBitmapInfo(kCGBitmapByteOrder32Big));
        CGColorSpaceRelease(space);
        if (!bitmap) { atlas = nil; return; }
        CGContextSetShouldSmoothFonts(bitmap, false);
        CGContextSetShouldAntialias(bitmap, true);
        atlasSide = minAtlasSide;
        while (atlasSide < std::max(cellW*2,cellH)) atlasSide *= 2;
        if (!resetAtlas(atlasSide)) atlas = nil;
    }

    Tile glyph(char32_t cp, std::u32string_view marks, int span, uint16_t flags, Upload& up) {
        if (cp>=0x2500 && cp<=0x253c && marks.empty()) {
            auto box = boxDrawing(cp);
            if (box.flags) return box;
        }
        unsigned font = fontIndex(flags);
        Tile* tile;
        if (cp < 128 && marks.empty() && span == 1) {
            tile = &ascii[font*128 + cp];
        } else {
            std::u32string key{char32_t(font*2 + span),cp};
            key.append(marks);
            tile = &others[std::move(key)];
        }
        if (tile->flags) return *tile;
        int w = cellW * span;
        if (penX+w > atlasSide) { penX = 0; penY += cellH; }
        if (penY+cellH > atlasSide) {
            full = true;
            // A double-width fallback must not sample the next atlas tile.
            return span == 1 ? ascii['?'] : Tile{};
        }

        @autoreleasepool {
            std::u32string text(1,cp);
            text.append(marks);
            NSString* s = [[NSString alloc] initWithBytes:text.data() length:4*text.size()
                                                 encoding:NSUTF32LittleEndianStringEncoding];
            auto string = [[NSAttributedString alloc] initWithString:s ?: @"�" attributes:@{
                NSFontAttributeName: fonts[font], NSForegroundColorAttributeName: NSColor.whiteColor
            }];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
            CGFloat advance = CTLineGetTypographicBounds(line,nullptr,nullptr,nullptr);
            CGContextClearRect(bitmap,CGRectMake(0,0,cellW*2,cellH));
            CGContextSaveGState(bitmap);
            if (advance > w+.5) CGContextScaleCTM(bitmap,w/advance,1);
            CGContextSetTextMatrix(bitmap,CGAffineTransformIdentity);
            CGContextSetTextPosition(bitmap,std::max(0.,floor((w-advance)/2)),baseline);
            CTLineDraw(line,bitmap);
            CGContextRestoreGState(bitmap);
            CFRelease(line);
            up.copy(bitmap,atlas,penX,penY,w,cellH);
        }
        tile->origin = unsigned(penX) | (unsigned(penY)<<16);
        tile->flags = hasInk;
        if ((cp >= 0x1f000 && cp <= 0x1faff) || marks.find(U'\ufe0f') != std::u32string_view::npos)
            tile->flags |= colorInk;
        penX += w;
        return *tile;
    }

    void populate(Slot& slot, const Frame& f, Upload& up) {
        auto* dst = static_cast<GPUCell*>(slot.cells.contents);
        bool dirty = slot.versions.size() != size_t(f.rows) || slot.cols != f.cols;
        slot.cols = f.cols;
        slot.versions.resize(f.rows);
        uploaded = 0;
        if (!ascii['?'].flags) glyph('?',{},1,0,up);
        for (int row = 0; row < f.rows; ++row) {
            const auto& line = f.lines[row];
            if (!dirty && slot.versions[row] == line.version) continue;
            ++uploaded;
            slot.versions[row] = line.version;
            size_t m = 0;
            Tile tile;
            for (int x = 0; x < f.cols; ++x) {
                const auto& [cp,style] = line.cells[x];
                uint32_t fg = style.fg > 0xffffff ? palette.fg : style.fg;
                uint32_t bg = style.bg > 0xffffff ? palette.bg : style.bg;
                if (unsigned(style.fgIndex-1)<16) fg = palette.ansi[style.fgIndex-1];
                if (unsigned(style.bgIndex-1)<16) bg = palette.ansi[style.bgIndex-1];
                if (style.flags & Dim) fg = dim(fg);
                if (style.flags & Inverse) std::swap(fg,bg);
                // Only the implicit terminal background reveals the window.
                // An explicit RGB identical to palette.bg is still opaque.
                bg = style.bg==Style{}.bg && !(style.flags&Inverse) ? background : bg|0xff000000;
                std::u32string_view marks;
                if (m < line.marks.size() && line.marks[m].x == x) marks = line.marks[m++].suffix;
                if (cp == 0) tile.origin += cellW;
                else if (cp == U' ' && marks.empty()) tile = {};
                else {
                    int span = 1 + (x+1 < f.cols && !line.cells[x+1].cp);
                    // Keep ordinary text in this loop. The cold path includes
                    // shaping and scratch allocations, even on a cache miss
                    // involving only a single Latin letter.
                    if (cp<128 && marks.empty() && span==1) {
                        tile = ascii[fontIndex(style.flags)*128+cp];
                        if (!tile.flags) tile = glyph(cp,marks,span,style.flags,up);
                    } else tile = glyph(cp,marks,span,style.flags,up);
                }
                dst[row*f.cols+x] = {tile.origin,fg,bg,style.flags | tile.flags};
            }
        }
    }

    // Prefer the latest completed buffer. Its versions match the last
    // viewport, so a single-line scroll only uploads the new line. Never
    // mutate buffers referenced by in-flight commands.
    unsigned availableSlot() const {
        for (unsigned i=0; i<slots.size(); ++i) {
            unsigned index = (currentSlot + i) % slots.size();
            const auto& slot = slots[index];
            if (!slot.last || slot.last.status >= MTLCommandBufferStatusCompleted) return index;
        }
        return slots.size();
    }

    id<MTLCommandBuffer> draw(const Frame& f, id<MTLTexture> texture, id<CAMetalDrawable> drawable) {
        const auto index = availableSlot();
        if (index == slots.size() || !bitmap) return nil;
        auto activePipeline = pipeline;
        if (background>>24 != 255) {
            if (!transparentPipeline) transparentPipeline = makePipeline(@"transparentFragment");
            activePipeline = transparentPipeline;
        }
        auto& slot = slots[index];
        if ((!atlas || full) && !resetAtlas(atlasSide)) return nil;
        size_t bytes = f.cols*f.rows*sizeof(GPUCell);
        if (slot.cells.length < bytes) {
            slot.cells = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
            slot.versions.clear();
        }
        if (!slot.cells || !texture || !atlas || !activePipeline) return nil;
        id<MTLCommandBuffer> command = [queue commandBuffer];
        Upload up{command,nil,nil,0};
        const bool hadEntries = penX || penY;
        populate(slot,f,up);
        // Allocate 1 MiB for a normal shell. Grow only on demand. The
        // existing command retains earlier blit destinations across rebuilds.
        if (full && hadEntries && atlasSide == maxAtlasSide && resetAtlas(atlasSide)) {
            populate(slot,f,up);
        }
        // On allocation failure keep the current valid texture and its
        // fallback tiles. A later draw will retry instead of blitting to nil.
        while (full && atlasSide < maxAtlasSide && resetAtlas(atlasSide * 2)) {
            populate(slot,f,up);
        }
        [up.blit endEncoding];
        Uniforms u{uint32_t(texture.width),uint32_t(texture.height),unsigned(cellW),unsigned(cellH),
                   unsigned(padding*scale),unsigned(f.cols),unsigned(f.rows),unsigned(f.base),
                   f.cursor,f.cursorShape ? f.cursorShape : shape,f.focused,f.selectionStart,f.selectionEnd,
                   unsigned(ceil(scale)),palette.cursor,palette.bg,palette.selection,palette.selectionText,background};
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        auto color = pass.colorAttachments[0];
        color.texture = texture;
        color.loadAction = MTLLoadActionClear;
        color.clearColor = MTLClearColorMake(((background>>16)&255)/255.,((background>>8)&255)/255.,
                                             (background&255)/255.,(background>>24)/255.);
        color.storeAction = MTLStoreActionStore;
        auto enc = [command renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:activePipeline];
        [enc setVertexBuffer:slot.cells offset:0 atIndex:0];
        [enc setVertexBytes:&u length:sizeof(u) atIndex:1];
        [enc setFragmentTexture:atlas atIndex:0];
        [enc setFragmentBytes:&u length:sizeof(u) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:f.rows*f.cols];
        [enc endEncoding];
        if (drawable) [command presentDrawable:drawable];
        [command commit];
        slot.last = command;
        currentSlot = index;
        return command;
    }
};

Renderer::Renderer(id<MTLDevice> gpu, const Renderer* sibling)
    : impl(std::make_unique<Impl>(gpu, sibling ? sibling->impl.get() : nullptr)) {}
Renderer::~Renderer() = default;
bool Renderer::canSubmit() const {
    return impl->availableSlot() != impl->slots.size();
}
bool Renderer::ready() const { return impl->pipeline && impl->queue; }
void Renderer::setFont(double points, double scale, const std::string& font, double lineHeight) {
    impl->configure(points,scale,font,lineHeight);
}
void Renderer::setTheme(const Palette& colors, int shape, double opacity) {
    impl->shape = shape;
    const auto background = premultiply(colors.bg,opacity);
    if (impl->palette == colors && impl->background == background) return;
    impl->palette = colors;
    impl->background = background;
    invalidateRows();
}
double Renderer::cellWidth() const { return impl->cellW/impl->scale; }
double Renderer::cellHeight() const { return impl->cellH/impl->scale; }
void Renderer::invalidateRows() {
    for (auto& slot : impl->slots) slot.versions.clear();
}
int Renderer::uploadedRows() const { return impl->uploaded; }
id<MTLCommandBuffer> Renderer::draw(const Frame& f, id<MTLTexture> texture, id<CAMetalDrawable> drawable) {
    return impl->draw(f,texture,drawable);
}
} // namespace cube
