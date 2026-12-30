#pragma once
#import <AppKit/AppKit.h>
#include "Launch.hpp"

@class TerminalView;
@protocol TerminalPaneHost <NSObject>
- (void)terminalDidFocus:(TerminalView*)view;
- (BOOL)terminal:(TerminalView*)view offerUpload:(NSArray<NSString*>*)paths;
- (void)terminalConnectionChanged:(TerminalView*)view;
- (void)terminalDidExit:(TerminalView*)view;
- (void)terminalTitleChanged:(TerminalView*)view;
- (void)addPaneItemsToMenu:(NSMenu*)menu;
@end

@interface TerminalView : NSView <NSTextInputClient,NSMenuItemValidation>
@property (nonatomic, weak) id<TerminalPaneHost> paneHost;
@property (nonatomic, readonly) NSString* paneTitle;
@property (nonatomic, readonly) uint64_t commandGeneration;
@property (nonatomic, readonly) NSString* themeHost;
@property (nonatomic, readonly) NSString* themePort;
@property (nonatomic, readonly) NSDictionary* theme;
- (instancetype)initWithFrame:(NSRect)bounds sharing:(TerminalView*)peer;
- (void)requestStop;
- (cube::Launch)tabProfile;
- (cube::Launch)fileProfile;
- (BOOL)isRemote;
- (BOOL)filesAvailable;
- (NSString*)fileSourceKey;
- (BOOL)acceptsFileSource:(NSString*)key;
- (NSString*)localDirectory;
- (BOOL)insertFilePaths:(NSArray<NSString*>*)paths;
- (BOOL)startSplitFrom:(TerminalView*)other;
- (void)setPaneActive:(BOOL)active dimmed:(BOOL)dimmed;
- (void)updateRefreshRate;
- (void)updateVisibility;
- (BOOL)start:(const cube::Launch*)profile;
- (BOOL)isVimForeground;
- (void)insertShellCommand:(NSString*)text;
- (void)toggleMeta:(id)sender;
- (void)toggleClipboard:(id)sender;
- (void)reconnect:(id)sender;
- (void)stopReconnect:(id)sender;
- (void)returnToShell:(id)sender;
- (void)sshDetails:(id)sender;
- (void)requestFrame;
- (void)shutdown;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)resetZoom:(id)sender;
- (void)clearHistory:(id)sender;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
@end
