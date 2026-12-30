// Build this small macOS utility to regenerate Cube.icns. Pass an empty .iconset directory.
#import <AppKit/AppKit.h>
#include <initializer_list>
static NSColor* color(unsigned rgb) {
    return [NSColor colorWithSRGBRed:(rgb>>16)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}
static void draw() {
    auto body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(100,100,824,824) xRadius:190 yRadius:190];
    [NSGraphicsContext saveGraphicsState];
    auto shadow = [NSShadow new];
    shadow.shadowBlurRadius = 29;
    shadow.shadowOffset = NSMakeSize(0,-17);
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.31];
    [shadow set];
    [color(0x142029) setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    auto gradient = [[NSGradient alloc] initWithStartingColor:color(0x263945) endingColor:color(0x0a101a)];
    [gradient drawInBezierPath:body angle:282];
    [[NSColor colorWithWhite:1 alpha:0.12] setStroke];
    body.lineWidth = 8;
    [body stroke];
    auto prompt = [NSBezierPath bezierPath];
    [prompt moveToPoint:NSMakePoint(320,686)];
    [prompt lineToPoint:NSMakePoint(496,512)];
    [prompt lineToPoint:NSMakePoint(320,338)];
    prompt.lineWidth = 91;
    prompt.lineCapStyle = NSLineCapStyleRound;
    prompt.lineJoinStyle = NSLineJoinStyleRound;
    [color(0x6de5c1) setStroke];
    [prompt stroke];
    auto cursor = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(514,294,250,88) xRadius:44 yRadius:44];
    [color(0xd9f8fa) setFill];
    [cursor fill];
}
int main(int argc,char** argv) {
    if (argc!=2) return 2;
    for (int side : {16,32,128,256,512}) for (int scale : {1,2}) @autoreleasepool {
        int size = side*scale;
        auto rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:size pixelsHigh:size
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
            bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        CGContextScaleCTM(NSGraphicsContext.currentContext.CGContext,size/1024.,size/1024.);
        draw();
        [NSGraphicsContext restoreGraphicsState];
        NSString* name = [NSString stringWithFormat:@"%s/icon_%dx%d%s.png",argv[1],side,side,scale==1?"":"@2x"];
        if (![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:name atomically:YES])
            return 1;
    }
}
