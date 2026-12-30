#import <AppKit/AppKit.h>
#import "Renderer.hpp"
#include <cassert>
#include <cstdio>
#include <cstdlib>

using namespace cube;

// Forward to the real Metal device, except for a requested transient texture
// allocation failure. Avoid exhausting the system's GPU memory in a test.
@interface AtlasFault : NSObject
@property(nonatomic,strong) id<MTLDevice> backing;
@property(nonatomic) BOOL failNextTexture;
@property(nonatomic) unsigned libraryBuilds;
@end
@implementation AtlasFault
- (id)forwardingTargetForSelector:(SEL)selector { return self.backing; }
- (id<MTLLibrary>)newLibraryWithSource:(NSString*)s options:(MTLCompileOptions*)o error:(NSError**)e {
    ++_libraryBuilds;
    return [self.backing newLibraryWithSource:s options:o error:e];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor*)desc {
    if (self.failNextTexture) { self.failNextTexture = NO; return nil; }
    return [self.backing newTextureWithDescriptor:desc];
}
@end

int main(int argc, char** argv) {
    @autoreleasepool {
        auto device = MTLCreateSystemDefaultDevice();
        if (!device) {
            fprintf(stderr,"No Metal device available.\n");
            return 77;
        }
        Renderer gpu(device);
        assert(gpu.ready());
        gpu.setFont(15,2);
        Terminal t(80,12);
        t.feed("\x1b[1;38;2;109;229;193m❯\x1b[0m printf 'Hello, 世界\\n'\r\n"
               "Hello, 世界\r\n"
               "\x1b[1mBold\x1b[0m  \x1b[3mItalic\x1b[0m  \x1b[4mUnderline\x1b[0m  \x1b[9mStrike\x1b[0m   A\u0301  🍎  ╭─┬─╮\r\n");
        for (int n=0; n<16; ++n) {
            t.feed("\x1b[48;5;" + std::to_string(n) + "m    ");
            if (n==7) t.feed("\x1b[0m\r\n");
        }
        t.feed("\x1b[0m\r\n\x1b[48;2;255;0;0m \x1b[0m RGB\r\n❯ ");
        t.feed("\0337\033[9;1H┌──┬──┐\r\n│  │  │\r\n└──┴──┘\0338");
        Frame frame;
        assert(frame.capture(t,0)==12);
        int w = 2*gpu.cellWidth(), h = 2*gpu.cellHeight();
        int width = w*frame.cols+4*padding, height = h*frame.rows+4*padding;
        auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:width height:height mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        auto target = [device newTextureWithDescriptor:d];
        auto draw = [&] {
            auto command = gpu.draw(frame,target);
            assert(command);
            [command waitUntilCompleted];
            if (command.error) NSLog(@"%@",command.error);
            assert(command.status == MTLCommandBufferStatusCompleted);
        };
        draw();
        assert(gpu.uploadedRows()==frame.rows);
        // Once Metal has finished, unchanged cells should not need to be
        // encoded again just because a different back buffer is available.
        for (int i=0;i<3;++i) { draw(); assert(gpu.uploadedRows()==0); }
        std::vector<uint32_t> pixels(width*height);
        [target getBytes:pixels.data() bytesPerRow:width*4
              fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
        assert((pixels.front()&0xffffff)==default_background);
        auto pixel = [&](int x,int y) { return pixels[(2*padding+y)*width+2*padding+x]&0xffffff; };
        assert(pixel(w/2,h*5+h/2)==0xff0000);
        assert(pixel(w*2+w/2,h*6+h/2)==default_cursor);
        for (int y=8*h+h/2; y<=10*h+h/2-1; ++y)
            assert(pixel(3*w+w/2-1,y)==default_foreground);
        for (int x=w/2; x<=6*w+w/2-1; ++x)
            assert(pixel(x,8*h+h/2-1)==default_foreground);
        int ink=0;
        for (int y=h; y<2*h; ++y)
            for (int x=7*w; x<11*w; ++x) ink+=pixel(x,y)!=default_background;
        assert(ink>100);
        if (argc==2) {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            auto ctx = CGBitmapContextCreate(pixels.data(),width,height,8,width*4,cs,
                 kCGImageAlphaPremultipliedFirst | CGBitmapInfo(kCGBitmapByteOrder32Little));
            CGImageRef image = CGBitmapContextCreateImage(ctx);
            auto rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
            NSData* data = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            assert([data writeToFile:[NSString stringWithUTF8String:argv[1]] atomically:YES]);
            CGImageRelease(image);
            CGContextRelease(ctx);
            CGColorSpaceRelease(cs);
        }
        t.feed("ls");
        assert(frame.capture(t,0)==1);
        draw();
        assert(gpu.uploadedRows()==1);
        t.feed("\x1b[12;1H\r\n");
        assert(frame.capture(t,0)==1);
        draw();
        assert(gpu.uploadedRows()==1);
        // Force a cold atlas to grow in a single draw. Both the first and
        // last glyph must survive the rebuild, including the right halves.
        t.feed("\033[2J\033[H\033[?25l");
        for (int i=0; i<440; ++i) t.screen.put(0x4e00+i,{});
        frame.capture(t,0);
        draw();
        [target getBytes:pixels.data() bytesPerRow:width*4
              fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
        for (int i : {0,439}) {
            int originX = i%40*2*w, originY = (i/40)*h;
            int count = 0;
            for (int y=0;y<h;++y)
                for (int x=0;x<2*w;++x)
                    count += pixel(originX+x,originY+y)!=default_background;
            assert(count>10);
        }
        draw();
        assert(gpu.uploadedRows()==0);
        // A failed initial allocation should be retried on the next draw.
        auto fault = [AtlasFault new];
        fault.backing = device;
        Renderer retry((id<MTLDevice>)fault);
        assert(retry.ready() && fault.libraryBuilds==1);
        Renderer sibling((id<MTLDevice>)fault,&retry);
        assert(sibling.ready() && fault.libraryBuilds==1);
        sibling.setFont(15,2);
        auto firstSplitDraw = sibling.draw(frame,target);
        assert(firstSplitDraw);
        [firstSplitDraw waitUntilCompleted];
        assert(!firstSplitDraw.error);
        fault.failNextTexture = YES;
        retry.setFont(15,2);
        auto recovered = retry.draw(frame,target);
        assert(recovered);
        [recovered waitUntilCompleted];
        assert(recovered.status == MTLCommandBufferStatusCompleted);
        t.screen.resize(72,15);
        assert(frame.capture(t,0)==15);
        draw();
        assert(gpu.uploadedRows()==15);

        // A palette update must reach old rows without a terminal mutation.
        // ANSI red originally equals #f47882; its explicit twin stays literal.
        Terminal colors(80,12);
        colors.feed("\033[41m \033[48;2;244;120;130m \033[48;2;64;96;128m \033[m "
                    "\033[31m─\033[m─ ─ \033[7m \033[mA\033[2;1H");
        frame={};
        frame.capture(colors,0);
        frame.selectionStart=7;
        frame.selectionEnd=8;
        auto capture=[&] {
            draw();
            [target getBytes:pixels.data() bytesPerRow:width*4
                  fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
        };
        auto sample=[&](int x,int y) { return pixels[(2*padding+y)*width+2*padding+x]; };
        capture();
        assert(pixel(0,0)==0xf47882 && pixel(w,0)==0xf47882);
        auto& p=colors.palette;
        p.ansi[1]=0x113355;
        p.bg=0x406080;
        p.fg=0xeeddbb;
        p.selection=0x992211;
        p.selectionText=0x99ff77;
        p.cursor=0x14e680;
        gpu.setTheme(p,5,.5);
        assert(frame.capture(colors,0)==0);
        capture();
        assert(gpu.uploadedRows()==frame.rows);
        assert(pixels[0]==0x80203040 && sample(3*w,0)==pixels[0]);
        assert(sample(0,0)==0xff113355 && sample(w,0)==0xfff47882);
        assert(sample(2*w,0)==0xff406080 && sample(9*w,0)==0xffeeddbb);
        assert(sample(4*w,h/2-1)==0xff113355 && sample(5*w,h/2-1)==0xffeeddbb);
        assert(sample(7*w,0)==0xff992211 && sample(7*w,h/2-1)==0xff99ff77);
        assert(sample(0,h)==0xff14e680 && sample(w/2,h)==pixels[0]); // beam
        bool antialiased=false;
        for (int y=0;y<h;++y) for (int x=10*w;x<11*w;++x) {
            uint32_t rgba=sample(x,y), alpha=rgba>>24;
            assert(alpha>=128 && (rgba&255)<=alpha && ((rgba>>8)&255)<=alpha && ((rgba>>16)&255)<=alpha);
            antialiased |= alpha>128 && alpha<255;
        }
        assert(antialiased);
        // Empty cells can be culled only when they carry no decoration,
        // cursor, selection or explicit background (including the same RGB).
        colors.feed("\033[3;1H\033[4m \033[0;9m \033[m \033[2;1H");
        frame.capture(colors,0);
        frame.selectionStart=2*frame.cols+2;
        frame.selectionEnd=frame.selectionStart+1;
        capture();
        assert(sample(w/2,3*h-5)==0xffeeddbb);
        assert(sample(w+w/2,2*h+h/2)==0xffeeddbb);
        assert(sample(2*w,2*h)==0xff992211);
        assert(sample(3*w,2*h)==pixels[0]);
        // The continuation cell of a wide glyph has no codepoint of its own.
        // Both halves must retain the glyph over a translucent background.
        colors.feed("\033[4;1H田\033[2;1H");
        frame.capture(colors,0);
        capture();
        for (int col=0; col<2; ++col) {
            int ink=0;
            for (int y=3*h; y<4*h; ++y)
                for (int x=col*w; x<(col+1)*w; ++x)
                    ink += (sample(x,y)>>24)>128;
            assert(ink>0);
        }
        assert(sample(2*w,3*h)==pixels[0]);
        colors.feed("\033[4 q"); // application overrides the configured beam
        assert(frame.capture(colors,0)==0);
        capture();
        assert(gpu.uploadedRows()==0);
        assert(sample(0,h)==pixels[0] && sample(w/2,2*h-1)==0xff14e680);
        gpu.setTheme(p,1,1.);
        colors.feed("\033[0 q");
        frame.capture(colors,0);
        capture();
        assert(sample(w/2,h)==0xff14e680 && sample(3*w,0)==0xff406080);
        assert(sample(0,0)==0xff113355 && sample(w,0)==0xfff47882);
        gpu.setFont(15,2,"Menlo");
        double base=gpu.cellHeight();
        gpu.setFont(15,2,"Menlo",1.5);
        assert(std::abs(gpu.cellHeight()-base*1.5)<=.25);
        draw();
        assert(gpu.uploadedRows()==frame.rows);
        gpu.setFont(15,2,"Menlo",1.5);
        draw();
        assert(!gpu.uploadedRows());
        printf("Metal smoke test passed on %s\n", device.name.UTF8String);
    }
}
