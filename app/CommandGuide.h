#pragma once
#import <AppKit/AppKit.h>
#import "CommandCatalog.h"
#import "VimGuide.h"

// Extra controls in the dedicated browser. Shell snippets and editor
// instructions have distinct types. Only CubeCommand.text is insertable.
@interface CommandGuide : NSObject
@property(nonatomic, readonly) NSSegmentedControl *tabs;
@property(nonatomic, readonly) NSButton *pin, *close, *action;
@property(nonatomic, readonly) BOOL vimPage;
@property(nonatomic, readonly) BOOL pinned;
@property(nonatomic, readonly) NSRect listFrame;
@property(nonatomic, readonly) NSString *section;
@property(nonatomic, readonly) NSTextField *help;
- (instancetype)initWithContent:(NSView*)content accent:(NSColor*)accent inVim:(BOOL)vim;
- (void)showVimPage;
- (void)refreshLanguage;
- (NSArray<CubeCommand*>*)commandsForQuery:(NSString*)query;
- (NSArray<CubeVimTip*>*)tipsForQuery:(NSString*)query;
- (void)preview:(CubeCommand*)command tip:(CubeVimTip*)tip;
@end
