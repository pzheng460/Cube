#import "CubeThemes.h"
#include <cube/terminal.hpp>
#include <cassert>
#include <cstdio>

static void run(NSString* root) {
    auto path=[root stringByAppendingPathComponent:@"config/themes.json"];
    setenv("CUBE_THEME_CONFIG",path.fileSystemRepresentation,1);
    assert([CubeThemes.path isEqual:path]);
    NSDictionary* initial=CubeThemes.settings;
    assert([initial[@"performanceMode"] isEqual:@"auto"]);
    assert([initial[@"commandSuggestions"] boolValue]);
    NSMutableDictionary* legacy=[initial mutableCopy];
    [legacy removeObjectForKey:@"performanceMode"];
    [legacy removeObjectForKey:@"commandSuggestions"];
    assert(![CubeThemes validationError:legacy]);
    assert([CubeThemes save:legacy error:nil] && [CubeThemes reload:nil]);
    assert([CubeThemes.settings isEqual:initial]);
    assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
    for (id bad in @[@"", @"Auto", @"turbo", @YES, NSNull.null, @[]]) {
        legacy[@"performanceMode"]=bad;
        assert([CubeThemes validationError:legacy] && ![CubeThemes save:legacy error:nil]);
    }
    [legacy removeObjectForKey:@"performanceMode"];
    for (id bad in @[@0, @1, @"false", NSNull.null]) {
        legacy[@"commandSuggestions"]=bad;
        assert([CubeThemes validationError:legacy]);
    }
    assert([[CubeThemes names:initial] isEqual:(@[@"Ink",@"Dusk",@"Paper"])]);
    NSDictionary* ink=[CubeThemes themeForHost:nil port:nil];
    cube::Palette builtIn;
    assert(cube::parseColor(ink[@"fg"])==builtIn.fg && cube::parseColor(ink[@"bg"])==builtIn.bg);
    for (int i=0;i<16;i++) assert(cube::parseColor(ink[@"ansi"][i])==builtIn.ansi[i]);
    assert([cube::themeAppearance(ink).name isEqual:NSAppearanceNameDarkAqua]);
    assert([cube::themeAppearance([CubeThemes resolve:@"Paper" settings:initial]).name isEqual:NSAppearanceNameAqua]);
    NSMutableDictionary* config=[initial mutableCopy];
    config[@"performanceMode"]=@"performance";
    config[@"commandSuggestions"]=@NO;
    config[@"themes"]=@{@"G":@{@"mode":@"glass"},@"P":@{@"mode":@"photo",@"extends":@"G"}};
    auto glass=[CubeThemes resolve:@"G" settings:config], photo=[CubeThemes resolve:@"P" settings:config];
    assert([glass[@"tint"] isEqual:@70] && [glass[@"blur"] isEqual:@24]);
    assert([photo[@"tint"] isEqual:@74] && [photo[@"blur"] isEqual:@0]);
    NSMutableDictionary* warm=[@{@"extends":@"Dusk",@"accent":@"#FFCC88",@"image":@"/private/file.png"} mutableCopy];
    config[@"themes"]=@{@"Warm":warm,@"Work":@{@"extends":@"Warm",@"size":@16}};
    config[@"hosts"]=@{@"prod":@"Paper",@"ops@prod":@"Dusk",@"prod:22":@"Warm",
                       @"ops@prod:22":@"Work",@"ops@[::1]:2022":@"Paper"};
    auto match=^(NSString* host,NSString* port) {
        return [CubeThemes nameForHost:host port:port settings:config];
    };
    assert([match(@"prod",@"") isEqual:@"Paper"] && [match(@"Prod",@"") isEqual:@"Ink"]);
    assert([match(@"someone@prod",@"23") isEqual:@"Paper"] && [match(@"ops@prod",@"23") isEqual:@"Dusk"]);
    assert([match(@"ops@prod",@"22") isEqual:@"Work"] && [match(@"someone@prod",@"22") isEqual:@"Warm"]);
    assert([match(@"ops@::1",@"2022") isEqual:@"Paper"]);
    assert(![CubeThemes validationError:config]);
    __block int updates=0;
    id observer=[NSNotificationCenter.defaultCenter addObserverForName:CubeThemeChanged object:nil queue:nil
        usingBlock:^(NSNotification*) { updates++; }];
    [CubeThemes preview:config];
    assert([CubeThemes.settings[@"performanceMode"] isEqual:@"performance"]);
    assert(![CubeThemes.settings[@"commandSuggestions"] boolValue]);
    config[@"performanceMode"]=@"efficiency";
    warm[@"accent"]=@"#000000";
    auto work=[CubeThemes themeForHost:@"ops@prod" port:@"22"];
    assert([work[@"cursor"] isEqual:@"#FFCC88"] && [work[@"size"] isEqual:@16]);
    assert([work[@"bg"] isEqual:[CubeThemes resolve:@"Dusk" settings:initial][@"bg"]]);
    assert(![NSFileManager.defaultManager fileExistsAtPath:path] && updates==1);
    [CubeThemes preview:nil];
    assert([CubeThemes.settings isEqual:initial] && updates==2);

    NSError* error=nil;
    [CubeThemes setSessionPerformanceMode:@"performance"];
    assert([CubeThemes save:config error:&error] && !error);
    warm[@"accent"]=@"#FFFFFF";
    assert([CubeThemes reload:&error] && !error);
    assert([[CubeThemes themeForHost:@"ops@prod" port:@"22"][@"accent"] isEqual:@"#000000"]);
    auto saved=CubeThemes.settings;
    assert([saved[@"performanceMode"] isEqual:@"efficiency"]);
    assert(![saved[@"commandSuggestions"] boolValue]);
    assert([CubeThemes.effectivePerformanceMode isEqual:@"performance"]);
    [CubeThemes setSessionPerformanceMode:nil];
    assert([CubeThemes.effectivePerformanceMode isEqual:@"efficiency"]);
    auto bytes=[CubeThemes exportTheme:@"Work" settings:saved];
    auto json=[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    assert(![json containsString:@"/private"] && ![json containsString:@"prod"]);
    assert(![json containsString:@"performanceMode"] && ![json containsString:@"commandSuggestions"]);
    assert([[CubeThemes importTheme:bytes into:config error:&error] isEqual:@"Work 2"]);
    assert([config[@"themes"][@"Work 2"][@"image"] isEqual:@""]);
    assert([config[@"themes"][@"Work 2"][@"size"] isEqual:@16]);
    assert([config[@"performanceMode"] isEqual:@"efficiency"]);
    assert([[CubeThemes importTheme:bytes into:config error:&error] isEqual:@"Work 3"]);
    auto sample=^(NSDictionary* values) {
        return [NSJSONSerialization dataWithJSONObject:@{@"format":@"cube-theme-preview/1",@"base":@"Ink",
            @"values":values} options:0 error:nil];
    };
    auto imported=[CubeThemes importTheme:sample(@{@"image":@"/private/other.png",@"tint":@55}) into:config error:&error];
    assert([imported isEqual:@"Ink 2"] && [config[@"themes"][imported][@"image"] isEqual:@""]);
    for (NSDictionary* invalid in @[@{@"performanceMode":@"auto"},@{@"extends":@"Unknown"},@{@"fg":@"#xyz000"},@{@"mode":@"video"},
          @{@"ansi":@[]},@{@"size":@70},@{@"blur":@YES},@{@"panelTint":@0},@{@"lh":NSNull.null}]) {
        NSDictionary* before=[config copy];
        assert(![CubeThemes importTheme:sample(invalid) into:config error:&error] && error);
        assert([before isEqual:config]);
    }
    config[@"themes"]=@{@"Work":@{@"extends":@"Warm"},@"Warm":@{@"extends":@"Work"}};
    assert([CubeThemes validationError:config]);
    assert(![CubeThemes save:config error:&error]);
    assert([CubeThemes reload:nil] && [CubeThemes.settings isEqual:saved]);
    assert([@"{}" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    assert(![CubeThemes reload:&error] && error && [CubeThemes.settings isEqual:saved]);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
}

int main() {
    @autoreleasepool {
        auto root=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        run(root);
        assert([NSFileManager.defaultManager removeItemAtPath:root error:nil]);
    }
    puts("Theme matching, inheritance, rollback, persistence and exchange passed");
}
