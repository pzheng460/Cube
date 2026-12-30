#import "view_snapshot.h"
#import "ThemeEditor.h"
#import "CubeThemes.h"
#import "Language.h"
#include <cassert>
#include <cstdio>

// A hidden non-activating panel and a private CUBE_THEME_CONFIG. Never use
// the user's settings, open a system panel, or synthesize global input.
static NSPanel* panel;
static NSString* shots;
@interface ThemeEditor (Testing)
- (void)display:(NSPanel*)window;
- (void)create:(NSString*)name;
- (void)rename:(NSString*)name;
- (void)deleteTheme;
- (void)importData:(NSData*)data;
- (void)choosePhoto:(NSString*)path;
- (void)reloadFile;
@end
@interface TestEditor : ThemeEditor @end
@implementation TestEditor
- (void)display:(NSPanel*)window {
    panel=window;
}
@end

static NSView* find(NSView* root,NSString* key) {
    if ([root.identifier isEqual:key]) return root;
    for (NSView* child in root.subviews) if (auto v=find(child,key)) return v;
    return nil;
}
static NSControl* field(NSString* key) {
    auto c=(NSControl*)find(panel.contentView,key);
    assert(c);
    return c;
}
static void change(NSString* key, NSInteger value=0) {
    auto c=field(key);
    assert(c.enabled);
    if ([c isKindOfClass:NSSegmentedControl.class]) [(NSSegmentedControl*)c setSelectedSegment:value];
    else if ([c isKindOfClass:NSSlider.class]) c.integerValue=value;
    assert([c sendAction:c.action to:c.target]);
}
static void select(NSString* key, NSString* title) {
    auto c=(NSPopUpButton*)field(key);
    assert([c itemWithTitle:title]);
    [c selectItemWithTitle:title];
    change(key);
}
static void snap(NSString* name) {
    saveTestView(panel.contentView,[shots stringByAppendingPathComponent:name]);
}
static void settle() {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
}
static void choosePhoto(ThemeEditor* editor,NSString* path) {
    [editor choosePhoto:path];
    assert(!field(@"save").enabled);
    auto end=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!field(@"save").enabled && end.timeIntervalSinceNow>0) settle();
    assert(field(@"save").enabled);
}
static void run(NSString* path) {
    assert([CubeThemes.path isEqual:path]);
    auto original=CubeThemes.settings;
    auto show=^{
        [TestEditor showForWindow:nil host:@"" port:@""];
        assert(panel.delegate);
        return (ThemeEditor*)panel.delegate;
    };
    auto editor=show();
    auto mode=^ { return [(NSSegmentedControl*)field(@"performanceMode") selectedSegment]; };
    auto suggestions=^ { return (NSButton*)field(@"commandSuggestions"); };
    auto language=^ { return [(NSSegmentedControl*)field(@"language") selectedSegment]; };
    assert(mode()==0 && suggestions().state==NSControlStateValueOn);
    assert(language()==1 && !CubeChinese());
    snap(@"default.png");
    change(@"language",2);
    assert(language()==2 && CubeChinese() && [CubeLanguage.preference isEqual:@"zh-Hans"]);
    assert([panel.title isEqual:@"Cube 设置"] && [[(NSButton*)field(@"save") title] isEqual:@"保存"]);
    assert([[CubeThemes validationError:@{}] containsString:@"配置"]);
    assert(!panel.documentEdited && [CubeThemes.settings isEqual:original]);
    snap(@"default-zh.png");
    change(@"language",0);
    assert(language()==0 && [CubeLanguage.preference isEqual:@"system"]);
    [CubeLanguage setPreference:@"en"];
    assert(language()==1 && [panel.title isEqual:@"Cube Settings"]);
    change(@"performanceMode",1);
    suggestions().state=NSControlStateValueOff;
    change(@"commandSuggestions");
    assert([CubeThemes.effectivePerformanceMode isEqual:@"performance"]);
    assert(![CubeThemes.settings[@"commandSuggestions"] boolValue]);
    snap(@"terminal.png");
    change(@"preset.Dusk");
    assert([CubeThemes.settings[@"default"] isEqual:@"Dusk"]);
    change(@"size",22);
    change(@"shape",1);
    select(@"font",@"Menlo");
    field(@"hex.accent").stringValue=@"00d0a0";
    change(@"hex.accent");
    settle();
    auto dusk=[CubeThemes resolve:@"Dusk" settings:CubeThemes.settings];
    assert([dusk[@"size"] intValue]==22 && [dusk[@"shape"] isEqual:@"bar"]);
    assert([dusk[@"font"] isEqual:@"Menlo"] && [dusk[@"cursor"] isEqual:@"#00D0A0"]);
    [editor create:@"Forest"];
    assert([CubeThemes.settings[@"themes"][@"Forest"][@"extends"] isEqual:@"Dusk"]);
    select(@"extends",@"Paper");
    change(@"page",1);
    auto well=(NSColorWell*)field(@"ansi.3");
    well.color=[NSColor colorWithSRGBRed:1 green:0 blue:0 alpha:1];
    change(@"ansi.3");
    settle();
    auto theme=[CubeThemes resolve:@"Forest" settings:CubeThemes.settings];
    assert([theme[@"ansi"][3] caseInsensitiveCompare:@"#ff0000"]==NSOrderedSame);
    snap(@"colors.png");
    change(@"page",2);
    change(@"mode",1);
    assert([[CubeThemes resolve:@"Forest" settings:CubeThemes.settings][@"blur"] intValue]==24);
    snap(@"glass.png");
    change(@"mode",2);
    assert([[CubeThemes resolve:@"Forest" settings:CubeThemes.settings][@"blur"] intValue]==0);
    change(@"fit",1);
    change(@"blur",12);
    change(@"panelTint",86);
    settle();
    theme=[CubeThemes resolve:@"Forest" settings:CubeThemes.settings];
    assert([theme[@"mode"] isEqual:@"photo"] && [theme[@"fit"] isEqual:@"contain"]);
    assert([theme[@"blur"] intValue]==12 && [theme[@"panelTint"] intValue]==86);
    snap(@"background.png");
    auto picture=[path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"check.png"];
    assert([@"wrong" writeToFile:picture atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    choosePhoto(editor,picture);
    assert([[CubeThemes resolve:@"Forest" settings:CubeThemes.settings][@"image"] isEqual:@""]);
    auto tiny=[[NSData alloc] initWithBase64EncodedString:
        @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        options:0];
    assert([tiny writeToFile:picture atomically:NO]);
    choosePhoto(editor,picture);
    assert([[CubeThemes resolve:@"Forest" settings:CubeThemes.settings][@"image"] isEqual:picture]);
    change(@"mountains");
    change(@"page",3);
    field(@"host").stringValue=@"dev@lab";
    field(@"port").stringValue=@"65536";
    change(@"bind");
    assert(![CubeThemes.settings[@"hosts"] count]);
    field(@"port").stringValue=@"2202";
    select(@"bindTheme",@"Forest");
    auto draft=CubeThemes.settings;
    [CubeLanguage setPreference:@"zh-Hans"];
    assert(language()==2 && panel.documentEdited && mode()==1);
    assert([(NSSegmentedControl*)field(@"page") selectedSegment]==3);
    assert([field(@"host").stringValue isEqual:@"dev@lab"] && [field(@"port").stringValue isEqual:@"2202"]);
    assert([[(NSPopUpButton*)field(@"bindTheme") titleOfSelectedItem] isEqual:@"Forest"]);
    assert([draft isEqual:CubeThemes.settings]);
    change(@"bind");
    snap(@"ssh-zh.png");
    change(@"language",1);
    snap(@"ssh.png");
    change(@"unbind");
    assert(![CubeThemes.settings[@"hosts"] count]);
    change(@"bind");
    [editor rename:@"Sea"];
    auto name=^{
        return [CubeThemes nameForHost:@"dev@lab" port:@"2202" settings:CubeThemes.settings];
    };
    assert([name() isEqual:@"Sea"] && !CubeThemes.settings[@"themes"][@"Forest"]);
    [editor create:@"Sprout"];
    select(@"theme",@"Sea");
    assert(![(NSPopUpButton*)field(@"extends") itemWithTitle:@"Sprout"]);
    [editor rename:@"Pine"];
    assert([CubeThemes.settings[@"themes"][@"Sprout"][@"extends"] isEqual:@"Pine"]);
    [editor rename:@"Sea"];
    auto exported=[CubeThemes exportTheme:@"Sea" settings:CubeThemes.settings];
    [editor importData:exported];
    assert(mode()==1 && suggestions().state==NSControlStateValueOff);
    assert(![CubeThemes.settings[@"default"] isEqual:@"Sea"]);
    [editor deleteTheme];
    assert([name() isEqual:@"Sea"]);
    select(@"theme",@"Sea");
    [editor deleteTheme];
    assert([name() isEqual:@"Paper"] && [CubeThemes.settings[@"themes"][@"Sprout"][@"extends"] isEqual:@"Paper"]);
    [panel close];
    settle();
    assert([CubeThemes.settings isEqual:original] && ![NSFileManager.defaultManager fileExistsAtPath:path]);

    [TestEditor showForWindow:nil host:@"dev@lab" port:@"2202"];
    assert(mode()==0 && suggestions().state==NSControlStateValueOn);
    change(@"performanceMode",2);
    change(@"preset.Paper");
    assert([name() isEqual:@"Paper"] && [CubeThemes.settings[@"default"] isEqual:@"Ink"]);
    snap(@"host.png");
    select(@"scope",@"Default theme");
    assert(mode()==2);
    assert([[(NSPopUpButton*)field(@"theme") titleOfSelectedItem] isEqual:@"Ink"]);
    select(@"scope",@"SSH · dev@lab:2202");
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([(NSPopUpButton*)field(@"scope") indexOfSelectedItem]==1);
    change(@"size",18);
    change(@"save");
    assert(!panel.delegate && [CubeThemes reload:nil]);
    assert([CubeThemes.effectivePerformanceMode isEqual:@"efficiency"]);
    assert([name() isEqual:@"Paper"]);
    auto saved=CubeThemes.settings;
    assert(!saved[@"language"] && [saved[@"themes"][@"Paper"][@"size"] isEqual:@18]);
    editor=show();
    assert(language()==2);
    change(@"preset.Paper");
    change(@"reset");
    assert(mode()==2);
    change(@"performanceMode",1);
    assert([[CubeThemes resolve:@"Paper" settings:CubeThemes.settings][@"size"] intValue]==14);
    [editor reloadFile];
    assert(mode()==2);
    assert([CubeThemes.settings isEqual:saved]);
    change(@"size",27);
    change(@"language",1);
    change(@"cancel");
    settle();
    assert(!panel.delegate && [CubeThemes.settings isEqual:saved]);
    assert([CubeLanguage.preference isEqual:@"en"]);
}
int main(int argc,char** argv) {
    @autoreleasepool {
        char temp[]="/private/tmp/cube-editor-XXXXXX";
        assert(mkdtemp(temp));
        auto root=[NSString stringWithUTF8String:temp];
        auto path=[root stringByAppendingPathComponent:@"themes.json"];
        assert(!setenv("CUBE_THEME_CONFIG",path.fileSystemRepresentation,1));
        assert(!setenv("CUBE_LANGUAGE","en",1));
        if (argc==2) shots=[NSString stringWithUTF8String:argv[1]];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        run(path);
        assert([NSFileManager.defaultManager removeItemAtPath:root error:nil]);
        puts("Live theme controls, inheritance, bindings, import, save and rollback passed");
    }
}
