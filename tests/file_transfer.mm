#import "FileTransfer.h"
#import "TransferRemote.hpp"
#include <cassert>
#include <cstdio>
#include <sys/stat.h>

static NSString* root;
static NSFileManager* fm;
static NSString* child(NSString* dir,NSString* name) { return [dir stringByAppendingPathComponent:name]; }
static void writeText(NSString* path,NSString* text) {
    assert([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]);
}
static void fakeSSH(NSString* body) {
    auto path=child(root,@"mux");
    writeText(path,body);
    assert(!chmod(path.fileSystemRepresentation,0700));
}
static NSArray* contents(NSString* dir) {
    NSArray* result=[fm contentsOfDirectoryAtPath:dir error:nil];
    assert(result);
    return result;
}

enum Expect { Done, Fail, Cancel, CancelEarly };
static int64_t run(const cube::Launch& profile, BOOL upload, NSArray* sources, NSString* dest,
                   Expect expect=Done, NSString* rename=nil) {
    __block BOOL finished=NO, preparing=NO;
    __block int64_t previous=0, bytes=-1;
    FileTransfer* job=[[FileTransfer alloc] initWithProfile:profile];
    job.downloadName=rename;
    __weak FileTransfer* weak=job;
    [job startUpload:upload sources:sources destination:dest progress:^(int64_t n,int64_t total,NSString* name) {
        assert(NSThread.isMainThread && !finished && name.length && n>=previous);
        if (total<0) preparing=YES;
        else {
            assert(n<=total && (bytes<0 || total==bytes));
            bytes=total;
            if (expect==Cancel && n>0 && n<total) [weak cancel];
        }
        previous=n;
    } completion:^(NSError* error) {
        assert(NSThread.isMainThread && !finished);
        if ((expect==Done)==!!error) { NSLog(@"Unexpected result %@ %@",sources,error); abort(); }
        if (expect==Cancel || expect==CancelEarly)
            assert([error.domain isEqual:NSCocoaErrorDomain] && error.code==NSUserCancelledError);
        finished=YES;
    }];
    if (expect==CancelEarly) [job cancel];
    job=nil;
    assert(!finished);
    NSDate* end=[NSDate dateWithTimeIntervalSinceNow:10];
    while (!finished && end.timeIntervalSinceNow>0) @autoreleasepool {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]];
    }
    assert(finished && (expect!=Done || (preparing && bytes==previous)));
    return bytes;
}

int main() {
    @autoreleasepool {
        char temp[]="/private/tmp/cube-transfer-XXXXXX";
        assert(mkdtemp(temp));
        root=[NSString stringWithUTF8String:temp];
        fm=NSFileManager.defaultManager;
        auto local=child(root,@"local");
        auto remote=child(root,@"remote");
        auto dst=child(root,@"download");
        auto dir=child(local,@"d ' $(touch INJECTED) # 中文");
        auto empty=child(dir,@"empty");
        auto bin=child(dir,@".hidden");
        auto lone=child(local,@"alone.txt");
        for (NSString* folder in @[local,remote,dst,dir,empty]) assert(!mkdir(folder.fileSystemRepresentation,0700));
        writeText(lone,@"hello");
        writeText(child(dir,@"zero"),@"");
        auto data=[NSMutableData dataWithLength:1024*1024+57];
        arc4random_buf(data.mutableBytes,data.length);
        assert([data writeToFile:bin atomically:NO]);
        fakeSSH(@(R"SH(#!/bin/sh
set -eu
case " $* " in
    *" -S "*" -T "*"ControlMaster=no"*"BatchMode=yes"*"ProxyCommand=/usr/bin/false"*" -- test.invalid "*) ;;
    *) exit 91 ;;
esac
export HOME="$PWD" PATH=/usr/bin:/bin
for command do :; done
exec /bin/sh -c "$command"
)SH"));
        cube::Launch profile;
        profile.host="test.invalid";
        profile.sshDirectory=root.fileSystemRepresentation;
        assert(profile.build());
        profile.command.front()=child(root,@"mux").fileSystemRepresentation;
        auto folder=child(remote,dir.lastPathComponent);
        auto single=child(remote,lone.lastPathComponent);
        assert([cube::transferCommand(YES,@[dir,lone],remote) isEqual:cube::transferCommand(YES,@[],remote)]);
        assert([cube::transferCommand(NO,@[single],dst) isEqual:cube::transferCommand(NO,@[single],@"")]);
        assert(run(profile,YES,@[dir,lone],remote)==int64_t(data.length)+5);
        assert([data isEqual:[NSData dataWithContentsOfFile:child(folder,@".hidden")]]);
        assert([fm fileExistsAtPath:child(folder,@"empty")]);
        assert([fm fileExistsAtPath:child(folder,@"zero")]);
        run(profile,NO,@[folder,single],dst);
        assert([data isEqual:[NSData dataWithContentsOfFile:child(child(dst,dir.lastPathComponent),@".hidden")]]);
        run(profile,NO,@[single],dst,Done,@"renamed");
        assert([[NSData dataWithContentsOfFile:child(dst,@"renamed")] isEqual:[NSData dataWithContentsOfFile:lone]]);
        run(profile,NO,@[single],dst,Fail,@"../escape");
        run(profile,NO,@[single],dst,Fail);
        writeText(lone,@"different");
        run(profile,YES,@[lone],remote,Fail);
        assert([[NSString stringWithContentsOfFile:single encoding:NSUTF8StringEncoding error:nil] isEqual:@"hello"]);
        auto link=child(local,@"link");
        assert(!symlink(bin.fileSystemRepresentation,link.fileSystemRepresentation));
        run(profile,YES,@[link],remote,Fail);
        auto nested=child(folder,@"link");
        assert(!symlink(bin.fileSystemRepresentation,nested.fileSystemRepresentation));
        run(profile,NO,@[folder],dst,Fail,@"copy");
        auto big=child(local,@"big");
        auto other=child(remote,@"bigremote");
        for (NSString* path in @[big,other]) {
            writeText(path,@"");
            assert(!truncate(path.fileSystemRepresentation,32*1024*1024));
        }
        run(profile,YES,@[big],remote,CancelEarly);
        run(profile,YES,@[big],remote,Cancel);
        run(profile,NO,@[other],dst,Cancel);
        assert(contents(remote).count==3 && contents(dst).count==3);
        assert(![fm fileExistsAtPath:child(root,@"INJECTED")]);
        run(cube::Launch{},YES,@[big],remote,Fail);
        fakeSSH(@"#!/bin/sh\nexit 127\n");
        run(profile,NO,@[other],dst,Fail);
        fakeSSH(@"#!/bin/sh\nprintf '\\000\\000\\000\\000'\nexit 1\n");
        run(profile,YES,@[big],remote,Fail);
        // A compromised remote cannot choose unrelated roots, escape the
        // staging folder or publish truncated data, even on a clean EOF.
        auto malicious = ^(NSString* rows,NSString* payload,int status) {
            fakeSSH([NSString stringWithFormat:
                @"#!/usr/bin/python3 -I\nimport struct,sys\nm=b'%@'\n"
                 "sys.stdout.buffer.write(struct.pack('!II',0,len(m))+m+b'%@')\n"
                 "sys.exit(%d)\n",rows,payload,status]);
            run(profile,NO,@[other],dst,Fail);
            assert(contents(dst).count==3 && ![fm fileExistsAtPath:child(root,@"escape")]);
        };
        malicious(@"[[\"bigremote\",-1],[\"bigremote/../../../escape\",1]]",@"x\\0\\0\\0\\0",0);
        malicious(@"[[\"alien\",1]]",@"x\\0\\0\\0\\0",0);
        malicious(@"[[\"bigremote\",-2]]",@"\\0\\0\\0\\0",0);
        malicious(@"[[\"bigremote\",20]]",@"short",0);
        malicious(@"[[\"bigremote\",1]]",@"x\\0\\0\\0\\0",1);
        // Create a colliding destination while the wire transfer is underway.
        // The first file must not be published when a sibling has appeared.
        fakeSSH(@(R"PY(#!/usr/bin/python3 -I
import struct,sys
open('download/B','xb').write(b'keep')
m = b'[["A",1],["B",1]]'
sys.stdout.buffer.write(struct.pack('!II',0,len(m))+m+b'ab\0\0\0\0')
)PY"));
        run(profile,NO,@[child(remote,@"A"),child(remote,@"B")],dst,Fail);
        assert(![fm fileExistsAtPath:child(dst,@"A")]);
        assert([[NSString stringWithContentsOfFile:child(dst,@"B") encoding:NSUTF8StringEncoding error:nil]
                isEqual:@"keep"]);
        assert([fm removeItemAtPath:root error:nil]);
        puts("Isolated mux file transfers, recursive binary data, cancellation and collisions passed");
    }
}
