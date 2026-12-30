#pragma once
#import <Foundation/Foundation.h>

namespace cube {

// Each control frame is a big-endian uint32 byte count followed by UTF-8.
// Empty status means success. The bounded JSON manifest gives the length
// of each binary file (-1 for a directory); file contents are never encoded.
inline constexpr char transferProgram[] = R"PY(
import sys, os, stat, json, base64, tempfile, struct, signal
from os import path as p
src, dst = sys.stdin.buffer, sys.stdout.buffer
chunk, maximum = 131072, 4194304

def abort(signum, frame):
    raise InterruptedError('Transfer cancelled')

def exact(n):
    data = src.read(n)
    if len(data) != n:
        raise EOFError('Incomplete transfer')
    return data

def frame(data=b''):
    dst.write(struct.pack('!I',len(data)))
    dst.write(data)
    dst.flush()

def discover(paths):
    entries, files, names = [], [], set()
    used = 0
    def visit(path, name, depth):
        nonlocal used
        used += len(name.encode())
        if depth > 96 or used > 2097152 or len(entries)>=32768:
            raise ValueError('Transfer has too many entries or very long paths')
        s = os.lstat(path)
        if stat.S_ISREG(s.st_mode):
            entries.append([name,s.st_size])
            files.append((path,s))
        elif stat.S_ISDIR(s.st_mode):
            entries.append([name,-1])
            with os.scandir(path) as children:
                for item in children:
                    visit(item.path,name+'/'+item.name,depth+1)
        else:
            raise ValueError('Cannot transfer a symlink or special file: '+name)
    for path in paths:
        name = p.basename(path)
        if not p.isabs(path) or not name or name in names:
            raise ValueError('Invalid or duplicate source')
        names.add(name)
        visit(path,name,1)
    data = json.dumps(entries,separators=(',',':'),ensure_ascii=False).encode()
    if len(data)>maximum:
        raise ValueError('Transfer manifest is too large')
    return data,files

def download(paths):
    data, files = discover(paths)
    frame()
    frame(data)
    for path, original in files:
        with os.fdopen(os.open(path, os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as f:
            current = os.fstat(f.fileno())
            if (not stat.S_ISREG(current.st_mode) or not os.path.samestat(original,current)
                    or original.st_size!=current.st_size):
                raise ValueError('Source changed during transfer')
            left = current.st_size
            while left:
                buf = f.read(min(left,chunk))
                if not buf:
                    raise IOError('Source was truncated')
                dst.write(buf)
                left -= len(buf)

def publish(source, target):
    import ctypes
    libc = ctypes.CDLL(None,use_errno=True)
    a,b = os.fsencode(source),os.fsencode(target)
    if sys.platform=='darwin':
        status = libc.renamex_np(a,b,4) # RENAME_EXCL
    elif sys.platform.startswith('linux') and hasattr(libc,'renameat2'):
        status = libc.renameat2(-100,a,-100,b,1) # AT_FDCWD, RENAME_NOREPLACE
    else:
        raise ValueError('Exclusive rename unavailable on this host')
    if status:
        n = ctypes.get_errno()
        raise OSError(n,os.strerror(n),target)

def upload(directory):
    if not p.isabs(directory) or not stat.S_ISDIR(os.lstat(directory).st_mode):
        raise ValueError('Invalid destination directory')
    frame()
    n = struct.unpack('!I',exact(4))[0]
    if n>maximum:
        raise ValueError('Transfer manifest is too large')
    entries = json.loads(exact(n).decode())
    if not entries or len(entries)>32768:
        raise ValueError('Invalid number of items')
    roots, seen, folders = [], set(), set()
    for name, size in entries:
        parts = name.split('/')
        if (len(parts)>96 or any(s in ('','.','..') for s in parts) or '\0' in name or
                name in seen or type(size)!=int or size < -1):
            raise ValueError('Invalid file entry')
        if len(parts)==1:
            if p.lexists(p.join(directory,name)):
                raise FileExistsError('Already exists: '+name)
            roots.append(name)
        elif p.dirname(name) not in folders:
            raise ValueError('Missing parent folder')
        seen.add(name)
        if size<0:
            folders.add(name)
    with tempfile.TemporaryDirectory(prefix='.cube-transfer-',dir=directory) as temp:
        frame()
        for name,size in entries:
            path = p.join(temp,name)
            if size<0:
                os.mkdir(path,0o700)
                continue
            with open(path,'xb') as f:
                while size:
                    buf = exact(min(size,chunk))
                    f.write(buf)
                    size -= len(buf)
        # A broken connection or cancelled upload never authorizes a rename.
        if exact(4)!=b'DONE':
            raise ValueError('Upload cancelled')
        # Another process may have added a destination during a long copy.
        # Reject the whole batch before publishing its first item if so.
        for name in roots:
            if p.lexists(p.join(directory,name)):
                raise FileExistsError('Already exists: '+name)
        for name in roots:
            publish(p.join(temp,name),p.join(directory,name))

try:
    signal.signal(signal.SIGHUP,abort)
    signal.signal(signal.SIGTERM,abort)
    os.umask(0o077)
    request = json.loads(base64.b64decode(sys.argv[2]).decode())
    if 'to' in request:
        upload(request['to'])
    else:
        download(request['from'])
    frame()
except Exception as e:
    frame((str(e) or 'Transfer failed')[:512].encode('utf8','replace'))
    sys.exit(1)
)PY";

// Do not serialize the local side, profile, SSH options or environment.
// Only the fixed helper and its data argument appear in the remote command.
inline NSString* transferCommand(BOOL upload, NSArray<NSString*>* sources, NSString* destination) {
    NSDictionary* request=upload ? @{@"to":destination} : @{@"from":sources};
    NSData* data=[NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (!data || data.length>64000) return nil;
    static NSString* program=[[NSData dataWithBytes:transferProgram length:sizeof(transferProgram)-1]
        base64EncodedStringWithOptions:0];
    return [NSString stringWithFormat:
        @"exec /bin/sh -c 'command -v python3 >/dev/null 2>&1 || exit 127; "
         "exec python3 -I -c \"import sys,base64;exec(base64.b64decode(sys.argv[1]))\" \"$@\"' "
         "cube %@ %@",program,[data base64EncodedStringWithOptions:0]];
}

} // namespace cube
