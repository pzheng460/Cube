#import "ImagePanel.h"
#import "Language.h"
#include <algorithm>
#include <cmath>

@interface PhotoCanvas : NSView
@property(nonatomic) NSImage* photo;
@property(nonatomic) CGFloat zoom;
- (void)fit:(id)sender;
@end

@implementation PhotoCanvas {
    NSPoint _pan, _anchor;
    NSButton *_fit, *_smaller, *_larger;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    _zoom=1;
    auto button=^(NSString* icon, SEL action, CGFloat x) {
        NSButton* b=icon ? [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil]
                                              target:self action:action] : [NSButton buttonWithTitle:@"" target:self action:action];
        b.frame=NSMakeRect(NSMidX(self.bounds)+x,9,icon ? 32 : 68,26);
        b.autoresizingMask=NSViewMinXMargin|NSViewMaxXMargin|NSViewMaxYMargin;
        b.bordered=NO;
        [self addSubview:b];
        return b;
    };
    _smaller=button(@"minus.magnifyingglass",@selector(smaller:),-72);
    _fit=button(nil,@selector(fit:),-34);
    _larger=button(@"plus.magnifyingglass",@selector(larger:),40);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:) name:CubeLanguageChanged object:nil];
    [self languageChanged:nil];
    return self;
}
- (void)updateZoomLabel {
    _fit.title=_zoom==1 ? CubeText(@"Fit",@"适应") : [NSString stringWithFormat:@"%.1f×",_zoom];
}
- (void)languageChanged:(NSNotification*)note {
    _smaller.toolTip=CubeText(@"Zoom out  −",@"缩小  −");
    _fit.toolTip=CubeText(@"Fit image  0",@"适应窗口  0");
    _larger.toolTip=CubeText(@"Zoom in  +",@"放大  +");
    for (NSButton* button in @[_smaller,_fit,_larger]) [button setAccessibilityLabel:button.toolTip];
    [self updateZoomLabel];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (void)cancelOperation:(id)sender { [self.window close]; }
- (NSRect)viewport { return NSMakeRect(0,44,NSWidth(self.bounds),MAX(1,NSHeight(self.bounds)-44)); }
- (void)setZoom:(CGFloat)value {
    CGFloat zoom=std::clamp(value,1.,12.);
    _pan.x*=zoom/_zoom;
    _pan.y*=zoom/_zoom;
    _zoom=zoom;
    [self updateZoomLabel];
    self.needsDisplay=YES;
    [self.window invalidateCursorRectsForView:self];
}
- (void)larger:(id)sender { self.zoom*=1.5; }
- (void)smaller:(id)sender { self.zoom/=1.5; }
- (void)fit:(id)sender { _pan=NSZeroPoint; self.zoom=1; }
- (void)resetCursorRects {
    if (_zoom>1) [self addCursorRect:self.viewport cursor:NSCursor.openHandCursor];
}
- (void)mouseDown:(NSEvent*)event {
    _anchor=event.locationInWindow;
    if (event.clickCount==2) self.zoom=_zoom>1 ? 1 : 2;
}
- (void)mouseDragged:(NSEvent*)event {
    NSPoint next=event.locationInWindow;
    _pan.x+=next.x-_anchor.x;
    _pan.y+=next.y-_anchor.y;
    _anchor=next;
    self.needsDisplay=YES;
}
- (void)magnifyWithEvent:(NSEvent*)event { self.zoom*=1+event.magnification; }
- (void)scrollWheel:(NSEvent*)event {
    self.zoom*=std::exp(std::clamp(event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? .008 : .15),-.45,.45));
}
- (void)keyDown:(NSEvent*)e {
    NSString* key=e.charactersIgnoringModifiers;
    if ([key isEqual:@"+"] || [key isEqual:@"="]) [self larger:nil];
    else if ([key isEqual:@"-"]) [self smaller:nil];
    else if ([key isEqual:@"0"]) [self fit:nil];
    else if ([key isEqual:@"\033"] || [key isEqual:@" "]) [self cancelOperation:nil];
    else [super keyDown:e];
}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithSRGBRed:.095 green:.118 blue:.149 alpha:1] setFill];
    NSRectFill(self.bounds);
    NSRect field=self.viewport;
    [[NSColor colorWithSRGBRed:.058 green:.071 blue:.09 alpha:1] setFill];
    NSRectFill(field);
    NSSize s=_photo.size;
    if (s.width<=0 || s.height<=0) return;
    CGFloat scale=MAX(.01,MIN((NSWidth(field)-20)/s.width,(NSHeight(field)-20)/s.height))*_zoom;
    CGFloat w=s.width*scale,h=s.height*scale;
    CGFloat x=MAX(0.,(w-NSWidth(field))/2),y=MAX(0.,(h-NSHeight(field))/2);
    _pan.x=std::clamp(_pan.x,-x,x);
    _pan.y=std::clamp(_pan.y,-y,y);
    NSRect target=NSMakeRect(NSMidX(field)-w/2+_pan.x,NSMidY(field)-h/2+_pan.y,w,h);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(field);
    [_photo drawInRect:target fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation ImagePanel
- (instancetype)init {
    if ((self=[super initWithContentRect:NSMakeRect(0,0,640,480)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO])) {
        self.releasedWhenClosed=NO;
        self.contentMinSize=NSMakeSize(220,170);
        self.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        self.contentView=[[PhotoCanvas alloc] initWithFrame:self.contentView.bounds];
    }
    return self;
}
- (void)showImage:(NSImage*)image title:(NSString*)title parent:(NSWindow*)parent {
    if (!image || !parent) return;
    self.title=title;
    NSRect screen=(parent.screen ?: NSScreen.mainScreen).visibleFrame;
    CGSize size=image.size;
    CGFloat scale=MIN(MIN(.83*NSWidth(screen),1100.)/MAX(1.,size.width),
                      MIN(.78*NSHeight(screen),840.)/MAX(1.,size.height));
    [self setContentSize:NSMakeSize(MAX(340.,ceil(size.width*scale)+20),MAX(240.,ceil(size.height*scale)+64))];
    PhotoCanvas* canvas=(PhotoCanvas*)self.contentView;
    canvas.photo=image;
    [canvas fit:nil];
    NSRect frame=self.frame;
    frame.origin=NSMakePoint(NSMidX(parent.frame)-NSWidth(frame)/2,NSMidY(parent.frame)-NSHeight(frame)/2);
    [self setFrame:[self constrainFrameRect:frame toScreen:parent.screen] display:NO];
    if (self.parentWindow!=parent) [parent addChildWindow:self ordered:NSWindowAbove];
    [self makeFirstResponder:canvas];
    [self makeKeyAndOrderFront:nil];
}
- (void)close {
    [self.parentWindow removeChildWindow:self];
    ((PhotoCanvas*)self.contentView).photo=nil;
    [super close];
}
@end
