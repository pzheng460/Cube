#include <initializer_list>
#import "ThemeBackdrop.h"
#import "CubeThemes.h"
#import <CoreImage/CoreImage.h>
#import "FileStore.h"
#import <QuartzCore/QuartzCore.h>

namespace {
// The built-in landscape is generated once at 2x. No resource lookup is
// needed when Cube runs as a command-line binary or in a test host.
CGImageRef mountains() {
    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c=CGBitmapContextCreate(nullptr,2400,1640,8,0,space,kCGImageAlphaPremultipliedLast);
    if (!c) { CGColorSpaceRelease(space); return nullptr; }
    CGContextTranslateCTM(c,0,1640);
    CGContextScaleCTM(c,2,-2);
    auto gradient=[&](NSArray* colors,const CGFloat* stops,CGPoint end) {
        auto g=CGGradientCreateWithColors(space,(__bridge CFArrayRef)colors,stops);
        CGContextDrawLinearGradient(c,g,{0,0},end,kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g);
    };
    auto color=[](NSString* s) { return (__bridge id)cube::themeColor(s).CGColor; };
    const CGFloat sky[]={0,.44,.7,1};
    gradient(@[color(@"#244B89"),color(@"#B08CC2"),color(@"#FFD69A"),color(@"#FBBBA7")],sky,{840,820});
    CGContextSetFillColorWithColor(c,cube::themeColor(@"#FFF1BC").CGColor);
    CGContextFillEllipseInRect(c,CGRectMake(830,204,164,164));
    auto ridge=[&](NSString* fill,std::initializer_list<CGPoint> line) {
        CGContextBeginPath(c);
        CGContextAddLines(c,line.begin(),line.size());
        CGContextAddLineToPoint(c,1200,820);
        CGContextAddLineToPoint(c,0,820);
        if (!fill) { CGContextClip(c); return; }
        CGContextSetFillColorWithColor(c,cube::themeColor(fill).CGColor);
        CGContextFillPath(c);
    };
    CGContextSaveGState(c);
    ridge(nil,{{0,370},{135,330},{350,440},{440,397},{525,420},{720,300},{775,319},{855,372},{885,367},{1000,430},{1200,345}});
    gradient(@[color(@"#856D9F"),color(@"#D29BA5")],nullptr,{0,820});
    CGContextRestoreGState(c);
    ridge(@"#565583",{{0,270},{165,378},{268,402},{390,455},{470,487},{604,536},{740,524},{850,501},{907,482},{1052,439},{1200,342}});
    ridge(@"#253F73",{{0,550},{145,488},{247,479},{368,505},{498,574},{649,595},{816,610},{1000,505},{1200,381}});
    CGContextSaveGState(c);
    ridge(nil,{{0,381},{102,570},{296,611},{409,641},{542,678},{690,640},{812,610},{904,586},{976,577},{1080,514},{1200,490}});
    gradient(@[color(@"#072E4A"),color(@"#196078")],nullptr,{1080,246});
    CGContextRestoreGState(c);
    CGContextMoveToPoint(c,0,541);
    CGContextAddQuadCurveToPoint(c,266,570,461,710);
    CGContextAddQuadCurveToPoint(c,656,850,1200,600);
    CGContextAddLineToPoint(c,1200,820);
    CGContextAddLineToPoint(c,0,820);
    CGContextSetFillColorWithColor(c,cube::themeColor(@"#102839").CGColor);
    CGContextFillPath(c);
    CGImageRef image=CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return image;
}

// This cache and the Core Image context are accessed on one serial queue.
// Keep the decoded source for blur slider changes, separately from its output.
id wallpaper(NSString* path,NSInteger blur) {
    static NSCache* cache=[NSCache new];
    cache.totalCostLimit=128*1024*1024;
    NSDictionary* attrs=path.length ? [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] : nil;
    NSArray* sourceKey=@[path,attrs.fileModificationDate ?: @0,@(attrs.fileSize),attrs[NSFileSystemFileNumber] ?: @0];
    NSArray* key=blur ? @[sourceKey,@(blur)] : sourceKey;
    id cached=[cache objectForKey:key];
    if (cached) return cached;
    auto remember=[&](id k,CGImageRef bitmap) {
        if (!bitmap) return;
        [cache setObject:(__bridge id)bitmap forKey:k cost:CGImageGetHeight(bitmap)*CGImageGetBytesPerRow(bitmap)];
        CGImageRelease(bitmap);
    };
    id source=[cache objectForKey:sourceKey];
    if (!source) {
        CGImageRef image=path.length ? [FileStore copyWallpaper:path] : mountains();
        if (!image) return path.length ? wallpaper(@"",blur) : nil;
        source=(__bridge id)image;
        remember(sourceKey,image);
    }
    if (!blur) return source;
    static CIContext* context=[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO}];
    CIImage* input=[CIImage imageWithCGImage:(__bridge CGImageRef)source];
    CIImage* result=[[input imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:blur];
    CGImageRef output=[context createCGImage:result fromRect:input.extent];
    id value=(__bridge id)output;
    remember(key,output);
    return value ?: source;
}
}

@implementation ThemeBackdrop {
    NSVisualEffectView* _glass;
    NSArray* _request;
}
- (instancetype)initWithFrame:(NSRect)rect {
    if ((self=[super initWithFrame:rect])) {
        self.wantsLayer=YES;
        self.layer.masksToBounds=YES;
    }
    return self;
}
- (NSView*)hitTest:(NSPoint)point { return nil; }
- (void)invalidateImage { _request=nil; }
- (void)applyTheme:(NSDictionary*)theme {
    BOOL photo=[theme[@"mode"] isEqual:@"photo"];
    NSInteger blur=[theme[@"blur"] integerValue];
    if (!photo) {
        _request=nil;
        self.layer.contents=nil;
        self.layer.backgroundColor=nil;
        if (!blur) { [_glass removeFromSuperview]; _glass=nil; return; }
        if (!_glass) {
            _glass=[[NSVisualEffectView alloc] initWithFrame:self.bounds];
            _glass.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
            _glass.state=NSVisualEffectStateActive;
            _glass.blendingMode=NSVisualEffectBlendingModeBehindWindow;
            [self addSubview:_glass];
        }
        // AppKit exposes materials, not a public continuous blur radius.
        _glass.material=blur<=12 ? NSVisualEffectMaterialTitlebar :
            blur<=28 ? NSVisualEffectMaterialSidebar : NSVisualEffectMaterialHUDWindow;
        return;
    }
    [_glass removeFromSuperview];
    _glass=nil;
    self.layer.backgroundColor=cube::themeColor(theme[@"bg"]).CGColor;
    self.layer.contentsGravity=[theme[@"fit"] isEqual:@"contain"] ? kCAGravityResizeAspect : kCAGravityResizeAspectFill;
    NSArray* request=@[theme[@"image"],@(blur)];
    if ([_request isEqual:request]) return;
    BOOL adjustingBlur=[_request.firstObject isEqual:request.firstObject];
    if (_request && !adjustingBlur) self.layer.contents=nil;
    _request=request;
    __weak ThemeBackdrop* weak=self;
    static dispatch_queue_t queue=dispatch_queue_create("dev.cube.wallpaper",DISPATCH_QUEUE_SERIAL);
    // Coalesce rapid slider movement. An older decode can never replace a
    // newer selection, even after closing the settings window.
    // Initial load and switching hosts can hit the cache immediately.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,adjustingBlur && blur ? 45*NSEC_PER_MSEC : 0),dispatch_get_main_queue(),^{
        ThemeBackdrop* view=weak;
        if (!view || view->_request!=request) return;
        dispatch_async(queue,^{ @autoreleasepool {
            id image=wallpaper(request.firstObject,blur);
            dispatch_async(dispatch_get_main_queue(),^{
                ThemeBackdrop* target=weak;
                if (!target || target->_request!=request) return;
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                target.layer.contents=image;
                [CATransaction commit];
            });
        }});
    });
}
@end
