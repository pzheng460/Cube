#import "CubeThemes.h"
#import "Language.h"
#include <cmath>
#include <cstdlib>

NSNotificationName const CubeThemeChanged=@"CubeThemeChanged";

namespace cube {
uint32_t parseColor(NSString* hex) {
    return hex.length==7 ? uint32_t(strtoul(hex.UTF8String+1,nullptr,16)) : 0;
}
NSColor* themeColor(NSString* hex) {
    uint32_t c=parseColor(hex);
    return [NSColor colorWithSRGBRed:(c>>16)/255. green:(c>>8&255)/255. blue:(c&255)/255. alpha:1];
}
NSColor* themeMix(NSColor* base,NSColor* text,CGFloat fraction) {
    return [base blendedColorWithFraction:fraction ofColor:text] ?: base;
}
NSAppearance* themeAppearance(NSDictionary* theme) {
    NSColor* p=themeColor(theme[@"panel"]);
    return [NSAppearance appearanceNamed:(.2126*p.redComponent+.7152*p.greenComponent+.0722*p.blueComponent>.53)
        ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
}
}

namespace {
NSDictionary *stored, *draft;
NSString* sessionMode;
NSMutableDictionary* resolved;
constexpr NSUInteger limit=2*1024*1024;
NSDictionary* initial() {
    return @{@"version":@1,@"default":@"Ink",@"hosts":@{},@"themes":@{},
             @"performanceMode":@"auto",@"commandSuggestions":@YES};
}
NSDictionary* withDefaults(NSDictionary* s) {
    if (!s || (s[@"performanceMode"] && s[@"commandSuggestions"])) return s;
    NSMutableDictionary* normalized=[s mutableCopy];
    if (!s[@"performanceMode"]) normalized[@"performanceMode"]=@"auto";
    if (!s[@"commandSuggestions"]) normalized[@"commandSuggestions"]=@YES;
    return [normalized copy];
}
NSDictionary* preset(NSString* colors,NSString* ansi) {
    NSArray* keys=@[@"bg",@"panel",@"fg",@"accent",@"sel",@"remote",@"divider",@"tab"];
    NSMutableDictionary* values=[@{@"font":@"",@"size":@14,@"lh":@1.5,@"shape":@"block",
        @"mode":@"solid",@"tint":@100,@"blur":@0,@"fit":@"cover",@"image":@"",@"panelTint":@100} mutableCopy];
    NSArray* palette=[colors componentsSeparatedByString:@" "];
    for (NSUInteger n=0;n<keys.count;n++) values[keys[n]]=[@"#" stringByAppendingString:palette[n]];
    auto indexes=[NSMutableArray array];
    for (NSString* code in [ansi componentsSeparatedByString:@" "]) [indexes addObject:[@"#" stringByAppendingString:code]];
    values[@"ansi"]=[indexes copy];
    return [values copy];
}
NSDictionary* presets() {
    static NSDictionary* values=@{
        @"Ink":preset(@"101419 181E26 DBE5ED 6DE5C1 325574 93C1FF 424D59 101419",
            @"20262F F47882 73D6A3 E9BC73 78ADF6 BF96EC 69CDD9 C2CDD8 778593 FF9297 8BE9B5 FFD58D 9AC9FF D7ADFF 90EFF0 F4F8FC"),
        @"Dusk":preset(@"211E2A 2C2838 ECE3DA F1B67D 58456D B8B3FF 554C64 26222F",
            @"322E40 E98893 A8CF99 EAC58D 9FBEF4 D4A0EF 8BD1C5 DACFD1 978FA5 FF9CAA C4E2AF FFDC9E B9D4FF E0BCFF 9FE6E4 FFF5ED"),
        @"Paper":preset(@"FAF9F5 EEECE6 23333B 006F63 BFDFDB 285891 C5C3BC F5F3EE",
            @"23333B B5374A 22703F 915400 285EA9 81409F 006C75 B5B9BC 657077 9C2039 155B31 764205 123C8F 6F2C85 005E65 F0F0EA")
    };
    return values;
}
BOOL string(id value,NSUInteger length) {
    return [value isKindOfClass:NSString.class] && [value length]<=length &&
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound;
}
BOOL validName(NSString* name) {
    return string(name,64) && name.length && [name isEqual:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
}
BOOL hex(id value) {
    static NSCharacterSet* invalid=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet;
    return string(value,7) && [value length]==7 && [value hasPrefix:@"#"] &&
        [[value substringFromIndex:1] rangeOfCharacterFromSet:invalid].location==NSNotFound;
}
BOOL num(id v,double min,double max) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v)!=CFBooleanGetTypeID()
        && [v doubleValue]>=min && [v doubleValue]<=max;
}
BOOL validField(NSString* k,id v) {
    if ([k isEqual:@"extends"]) return validName(v);
    if ([k isEqual:@"font"]) return string(v,128);
    if ([k isEqual:@"image"]) return string(v,4096) && (![v length] || [v hasPrefix:@"/"]);
    if ([k isEqual:@"size"]) return num(v,9,36);
    if ([k isEqual:@"lh"]) return num(v,1.1,1.9);
    if ([k isEqual:@"tint"] || [k isEqual:@"panelTint"]) return num(v,20,100);
    if ([k isEqual:@"blur"]) return num(v,0,44);
    if ([k isEqual:@"fit"]) return [@[@"cover",@"contain"] containsObject:v];
    if ([k isEqual:@"mode"]) return [@[@"solid",@"glass",@"photo"] containsObject:v];
    if ([k isEqual:@"shape"]) return [@[@"bar",@"block",@"line"] containsObject:v];
    if ([k isEqual:@"ansi"]) {
        if (![v isKindOfClass:NSArray.class] || [v count]!=16) return NO;
        for (id code in v) if (!hex(code)) return NO;
        return YES;
    }
    return ([k isEqual:@"cursor"] || presets()[@"Ink"][k]) && hex(v);
}
BOOL fail(NSError** error,NSString* message,NSError* cause=nil) {
    if (error) {
        NSMutableDictionary* info=[NSMutableDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey];
        if (cause) info[NSUnderlyingErrorKey]=cause;
        *error=[NSError errorWithDomain:@"dev.cube.themes" code:1 userInfo:info];
    }
    return NO;
}
void publish(BOOL reload=NO) {
    resolved=[NSMutableDictionary dictionary];
    [NSNotificationCenter.defaultCenter postNotificationName:CubeThemeChanged object:CubeThemes.class
        userInfo:reload ? @{@"reload":@YES} : nil];
}
NSDictionary* freeze(NSDictionary* s) {
    // The editor owns mutable nested overrides. Never allow a later edit to
    // change a saved snapshot or a queued repaint.
    auto data=[NSJSONSerialization dataWithJSONObject:s options:0 error:nil];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}
}

@implementation CubeThemes
+ (NSString*)path {
    const char* p=getenv("CUBE_THEME_CONFIG");
    return p && *p ? [NSString stringWithUTF8String:p] :
        [NSHomeDirectory() stringByAppendingPathComponent:@".config/cube/themes.json"];
}
+ (NSDictionary*)settings {
    if (!stored) {
        stored=initial();
        resolved=[NSMutableDictionary dictionary];
        if ([NSFileManager.defaultManager fileExistsAtPath:self.path]) {
            NSError* error=nil;
            if (![self reload:&error]) NSLog(@"Cube · %@",error.localizedDescription);
        }
    }
    return draft ?: stored;
}
+ (NSArray<NSString*>*)names:(NSDictionary*)s {
    NSMutableArray* names=[@[@"Ink",@"Dusk",@"Paper"] mutableCopy];
    for (NSString* k in [[s[@"themes"] allKeys] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
        if (!presets()[k]) [names addObject:k];
    return names;
}
+ (NSArray<NSString*>*)performanceModes {
    return @[@"auto",@"performance",@"efficiency"];
}
+ (void)setSessionPerformanceMode:(NSString*)value {
    if ((value && ![self.performanceModes containsObject:value]) || sessionMode==value || [sessionMode isEqual:value]) return;
    sessionMode=[value copy];
    publish();
}
+ (NSString*)sessionPerformanceMode { return sessionMode; }
+ (NSString*)effectivePerformanceMode { return sessionMode ?: self.settings[@"performanceMode"]; }
+ (NSDictionary*)backgroundDefaults:(NSString*)mode {
    if ([mode isEqual:@"glass"]) return @{@"mode":mode,@"tint":@70,@"blur":@24};
    if ([mode isEqual:@"photo"]) return @{@"mode":mode,@"tint":@74,@"blur":@0};
    return @{@"mode":@"solid",@"tint":@100,@"blur":@0};
}
+ (NSDictionary*)resolve:(NSString*)name settings:(NSDictionary*)s {
    NSMutableArray* chain=[NSMutableArray array];
    for (int depth=0;depth<=128;depth++) {
        NSDictionary* entry=s[@"themes"][name];
        if (entry) [chain addObject:entry];
        if (presets()[name]) break;
        name=entry[@"extends"] ?: @"Ink";
    }
    NSMutableDictionary* result=[(presets()[name] ?: presets()[@"Ink"]) mutableCopy];
    for (NSDictionary* item in chain.reverseObjectEnumerator) {
        // Sparse files should produce a visible background even when the
        // inherited preset was opaque. Child overrides still win.
        NSString* mode=item[@"mode"];
        if (mode && ![mode isEqual:result[@"mode"]])
            [result addEntriesFromDictionary:[self backgroundDefaults:mode]];
        [result addEntriesFromDictionary:item];
    }
    [result removeObjectForKey:@"extends"];
    if (!result[@"cursor"]) result[@"cursor"]=result[@"accent"];
    return [result copy];
}
+ (NSString*)validationError:(NSDictionary*)s {
    if (![s isKindOfClass:NSDictionary.class] || !num(s[@"version"],1,1) ||
        ![s[@"themes"] isKindOfClass:NSDictionary.class] || ![s[@"hosts"] isKindOfClass:NSDictionary.class] ||
        !validName(s[@"default"])) return CubeText(@"Expected a Cube theme configuration, version 1.",@"请选择版本为 1 的 Cube 主题配置文件。");
    if (s[@"performanceMode"] && ![self.performanceModes containsObject:s[@"performanceMode"]])
        return CubeText(@"Choose Auto, Performance or Efficiency for the global mode.",@"全局模式可选自动、性能或节能。");
    id suggestions=s[@"commandSuggestions"];
    if (suggestions && (![suggestions isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)suggestions)!=CFBooleanGetTypeID()))
        return CubeText(@"Set commandSuggestions to true or false.",@"请将 commandSuggestions 设为 true 或 false。");
    NSDictionary* themes=s[@"themes"], *hosts=s[@"hosts"];
    if (themes.count>128 || hosts.count>2048) return CubeText(@"Too many themes or SSH bindings.",@"主题或 SSH 绑定数量超出限制。");
    auto exists=^BOOL(NSString* name) {
        return validName(name) && (presets()[name] || themes[name]);
    };
    if (!exists(s[@"default"])) return CubeText(@"The default theme does not exist.",@"默认主题不存在。");
    for (NSString* name in themes) {
        NSDictionary* entry=themes[name];
        if (!validName(name) || ![entry isKindOfClass:NSDictionary.class])
            return CubeText(@"Enter a theme name of 1–64 characters without leading or trailing spaces.",@"主题名称须为 1–64 个字符，首尾不能有空格。");
        for (NSString* k in entry) if (![k isKindOfClass:NSString.class] || !validField(k,entry[k]))
            return [NSString stringWithFormat:CubeText(@"Invalid setting “%@” in %@.",@"主题“%2$@”中的设置“%1$@”无效。"),k,name];
        if (entry[@"extends"] && (presets()[name] || !exists(entry[@"extends"])))
            return [NSString stringWithFormat:CubeText(@"Invalid parent theme for %@.",@"“%@”的基础主题无效。"),name];
    }
    for (NSString* name in themes) {
        NSString* current=name;
        for (NSUInteger i=0;current;i++) {
            if (i>themes.count) return [NSString stringWithFormat:CubeText(@"Circular inheritance in %@.",@"主题“%@”存在循环继承。"),name];
            current=themes[current][@"extends"];
        }
    }
    for (NSString* key in hosts)
        if (!string(key,512) || !key.length || [key rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound ||
            !exists(hosts[key])) return CubeText(@"Check SSH host names and their assigned themes.",@"请检查 SSH 主机名及其绑定的主题。");
    return nil;
}
+ (BOOL)reload:(NSError**)error {
    NSString* path=self.path;
    NSError* cause=nil;
    NSDictionary* attrs=[NSFileManager.defaultManager attributesOfItemAtPath:path error:&cause];
    if (!attrs) {
        if (cause.code==NSFileReadNoSuchFileError || cause.code==NSFileNoSuchFileError)
            return fail(error,CubeText(@"No saved settings found. Save your changes first.",@"尚无设置文件，请先保存更改。"),cause);
        return fail(error,CubeText(@"Cannot access the settings file.",@"无法访问设置文件。"),cause);
    }
    if (![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize>limit)
        return fail(error,CubeText(@"Choose a regular Cube configuration file up to 2 MiB.",@"请选择不超过 2 MiB 的普通 Cube 配置文件。"));
    NSData* data=[NSData dataWithContentsOfFile:path options:0 error:&cause];
    if (!data) return fail(error,CubeText(@"Cannot read the settings file.",@"无法读取设置文件。"),cause);
    NSDictionary* s=[NSJSONSerialization JSONObjectWithData:data options:0 error:&cause];
    if (!s) return fail(error,CubeText(@"The settings file contains invalid JSON.",@"设置文件的 JSON 格式无效。"),cause);
    NSString* problem=[self validationError:s];
    if (problem) return fail(error,problem);
    stored=withDefaults(s);
    draft=nil;
    publish(YES);
    return YES;
}
+ (void)preview:(NSDictionary*)settings {
    if (settings && [self validationError:settings]) return;
    draft=settings ? withDefaults(freeze(settings)) : nil;
    publish();
}
+ (BOOL)save:(NSDictionary*)s error:(NSError**)error {
    NSString* problem=[self validationError:s];
    if (problem) return fail(error,problem);
    NSError* cause=nil;
    NSData* data=[NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:&cause];
    if (!data) return fail(error,CubeText(@"Cannot encode the settings as JSON.",@"无法将设置转换为 JSON。"),cause);
    if (data.length>limit) return fail(error,CubeText(@"Configuration exceeds 2 MiB.",@"配置文件大小超过 2 MiB。"));
    NSString* path=self.path.stringByStandardizingPath;
    if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&cause] ||
        ![data writeToFile:path options:NSDataWritingAtomic error:&cause])
        return fail(error,CubeText(@"Cannot save settings. Check folder permissions and free space.",
                                   @"无法保存设置，请检查文件夹权限和可用空间。"),cause);
    stored=withDefaults([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
    draft=nil;
    publish();
    return YES;
}
+ (NSData*)exportTheme:(NSString*)name settings:(NSDictionary*)settings {
    NSMutableDictionary* values=[[self resolve:name settings:settings] mutableCopy];
    [values removeObjectForKey:@"image"]; // Keep hostnames and filesystem paths private.
    return [NSJSONSerialization dataWithJSONObject:@{@"format":@"cube-theme/1",@"name":name,@"values":values}
        options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
}
+ (NSString*)importTheme:(NSData*)data into:(NSMutableDictionary*)s error:(NSError**)error {
    if (!data.length || data.length>limit) { fail(error,CubeText(@"Choose a Cube theme file up to 2 MiB.",@"请选择不超过 2 MiB 的 Cube 主题文件。")); return nil; }
    NSError* cause=nil;
    NSDictionary* item=[NSJSONSerialization JSONObjectWithData:data options:0 error:&cause];
    if (!item) {
        fail(error,CubeText(@"The theme file contains invalid JSON.",@"主题文件的 JSON 格式无效。"),cause);
        return nil;
    }
    bool valid=[item isKindOfClass:NSDictionary.class];
    bool legacy=valid && [item[@"format"] isEqual:@"cube-theme-preview/1"];
    NSString* base=valid ? item[legacy ? @"base" : @"name"] : nil;
    if (!validName(base) || !(legacy || [item[@"format"] isEqual:@"cube-theme/1"]) ||
        ![item[@"values"] isKindOfClass:NSDictionary.class] || ![item[@"values"] count] || item[@"values"][@"extends"]) {
        fail(error,CubeText(@"Choose a Cube theme export.",@"请选择从 Cube 导出的主题文件。")); return nil;
    }
    NSMutableDictionary* values=[item[@"values"] mutableCopy];
    values[@"image"]=@""; // Imports cannot open arbitrary files on the receiving Mac.
    NSMutableDictionary* themes=[s[@"themes"] mutableCopy];
    NSString* name=base;
    for (int n=2;presets()[name] || themes[name];n++) {
        NSString* suffix=[NSString stringWithFormat:@" %d",n];
        NSUInteger end=MIN(base.length,64-suffix.length);
        while (end && CFStringIsSurrogateHighCharacter([base characterAtIndex:end-1])) end--;
        name=[[base substringToIndex:end] stringByAppendingString:suffix];
    }
    themes[name]=[values copy];
    NSMutableDictionary* candidate=[s mutableCopy];
    candidate[@"themes"]=themes;
    NSString* issue=[self validationError:candidate];
    if (issue) { fail(error,issue); return nil; }
    s[@"themes"]=[themes copy];
    return name;
}
+ (NSString*)bindingKey:(NSString*)host port:(NSString*)port {
    if (!host.length || !port.length) return host ?: @"";
    NSRange at=[host rangeOfString:@"@" options:NSBackwardsSearch];
    NSUInteger start=at.location==NSNotFound ? 0 : NSMaxRange(at);
    NSString* address=[host substringFromIndex:start];
    if ([address containsString:@":"] && ![address hasPrefix:@"["])
        host=[NSString stringWithFormat:@"%@[%@]",[host substringToIndex:start],address];
    return [NSString stringWithFormat:@"%@:%@",host,port];
}
+ (NSString*)nameForHost:(NSString*)host port:(NSString*)port settings:(NSDictionary*)s {
    if (!host.length) return s[@"default"];
    NSDictionary* hosts=s[@"hosts"];
    NSString* alias=[host componentsSeparatedByString:@"@"].lastObject;
    if (port.length) {
        NSString* exact=hosts[[self bindingKey:host port:port]] ?: hosts[[self bindingKey:alias port:port]];
        if (exact) return exact;
    }
    return hosts[host] ?: hosts[alias] ?: s[@"default"];
}
+ (NSDictionary*)themeForHost:(NSString*)host port:(NSString*)port {
    NSDictionary* s=self.settings;
    NSString* name=[self nameForHost:host port:port settings:s];
    if (!resolved) resolved=[NSMutableDictionary dictionary];
    if (!resolved[name]) resolved[name]=[self resolve:name settings:s];
    return resolved[name];
}
@end
