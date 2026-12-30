#pragma once
#import <Foundation/Foundation.h>

namespace cube {

// One noninteractive mux channel per operation. Requests are JSON data,
// never shell syntax. Images use a NUL prefix and raw bytes instead of base64.
inline constexpr char fileProgram[] = R"PY(
import os, sys, json, base64, stat, shutil, tempfile, subprocess
from os import path as p

def initial(q):
    name, pid = q['session'], q['pid']
    path = ''
    try:
        if name:
            args = ['tmux'] + (['-L','cube','-f','/dev/null'] if q['managed'] else [])
            args += ['-u','display-message','-p','-t','='+name+':','#{pane_current_path}']
            path = subprocess.check_output(args, timeout=3).decode().rstrip('\n')
        elif pid and pid.isdigit():
            if p.isdir('/proc/'+pid):
                path = os.readlink('/proc/'+pid+'/cwd')
            elif p.exists('/usr/sbin/lsof'):
                args = ['/usr/sbin/lsof','-a','-p',pid,'-d','cwd','-Fn']
                lines = subprocess.check_output(args, timeout=3).decode().splitlines()
                path = next((s[1:] for s in lines if s.startswith('n')), '')
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    for candidate in (path, q['directory'], p.expanduser('~')):
        if p.isabs(candidate) and p.isdir(candidate):
            return p.realpath(candidate)
    raise ValueError('Cannot determine remote directory')

def directory(path):
    if not stat.S_ISDIR(os.lstat(path).st_mode):
        raise ValueError('Expected a directory, not a link')

def listing(path):
    directory(path)
    entries = []
    with os.scandir(path) as tree:
        for node in tree:
            if len(entries) >= 12000:
                raise ValueError('More than 12000 items in directory')
            try:
                s = node.stat(follow_symlinks=False)
            except FileNotFoundError:
                continue
            entries.append(dict(name=node.name, dir=stat.S_ISDIR(s.st_mode),
                link=stat.S_ISLNK(s.st_mode), size=s.st_size, mtime=s.st_mtime))
    return dict(entries=entries,path=path)

def preview(path, image):
    s = os.lstat(path)
    limit = 24*1024*1024 if image else 131072
    def allowed(s):
        if stat.S_ISREG(s.st_mode) and 0 <= s.st_size <= limit:
            return True
        if image:
            raise ValueError('Image must be a regular file up to 24 MiB')
        return False
    if not allowed(s): return {}
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), 'rb') as f:
        s = os.fstat(f.fileno())
        if not allowed(s): return {}
        data = f.read(s.st_size+1 if image else limit+1)
    if image:
        if len(data)!=s.st_size or not data:
            raise ValueError('Image is empty or changed during preview')
        sys.stdout.buffer.write(b'\0')
        sys.stdout.buffer.write(data)
        return None
    if len(data)>limit or b'\0' in data:
        return {}
    try:
        return dict(text=data.decode('utf8'))
    except UnicodeDecodeError:
        return {}

def commit(src, dst):
    # os.rename and shutil.move may replace an item created after preflight.
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    a, b = os.fsencode(src), os.fsencode(dst)
    if sys.platform == 'darwin':
        rc = libc.renamex_np(a,b,4) # RENAME_EXCL
    elif sys.platform.startswith('linux') and hasattr(libc,'renameat2'):
        rc = libc.renameat2(-100,a,-100,b,1) # AT_FDCWD, RENAME_NOREPLACE
    else:
        raise ValueError('This host does not support exclusive rename')
    if rc:
        n = ctypes.get_errno()
        raise OSError(n,os.strerror(n),dst)

def perform(q):
    op, path, items = q['op'], q['path'], q['sources']
    if op=='list':
        return listing(path or initial(q))
    if op in ('preview','image'):
        return preview(path,op=='image')
    if op=='mkdir':
        os.mkdir(path)
        return {}
    if op=='create':
        with open(path, 'xb'): pass
        return {}
    if op=='trash':
        parent = p.expanduser('~/.local/share/Cube/Trash')
        os.makedirs(parent, mode=0o700, exist_ok=True)
        directory(parent)
        path = tempfile.mkdtemp(prefix='items-',dir=parent)
    parent = p.dirname(path) if op=='rename' else path
    directory(parent)
    destinations = {}
    for src in items:
        mode = os.lstat(src).st_mode
        dst = path if op=='rename' else p.join(path,p.basename(src))
        if dst in destinations or p.lexists(dst):
            raise FileExistsError('Already exists: '+dst)
        if stat.S_ISDIR(mode):
            probe = p.realpath(parent)
            while probe != '/':
                if p.samefile(src,probe):
                    raise ValueError('Cannot place a directory inside itself')
                probe = p.dirname(probe)
        destinations[dst] = (src,mode)
    for dst,(src,mode) in destinations.items():
        if op=='copy':
            with tempfile.TemporaryDirectory(dir=parent) as tmp:
                staged = p.join(tmp,'item')
                if stat.S_ISDIR(mode):
                    shutil.copytree(src,staged,symlinks=True)
                elif stat.S_ISLNK(mode):
                    os.symlink(os.readlink(src),staged)
                elif stat.S_ISREG(mode):
                    shutil.copy2(src,staged,follow_symlinks=False)
                else:
                    raise ValueError('Cannot copy special files')
                commit(staged,dst)
        else:
            commit(src,dst)
    return dict(message='Moved to '+path) if op=='trash' else {}

try:
    request = json.loads(base64.b64decode(sys.argv[2]).decode())
    result = perform(request)
    if result is not None:
        print(json.dumps(result,separators=(',',':')))
except Exception as e:
    print(json.dumps(dict(error=str(e)[:1024])))
)PY";

inline NSString* fileCommand(NSDictionary* request) {
    NSData* query=[NSJSONSerialization dataWithJSONObject:request options:NSJSONWritingSortedKeys error:nil];
    if (!query || query.length>64000) return nil;
    static NSString* code=[[NSData dataWithBytes:fileProgram length:sizeof(fileProgram)-1]
        base64EncodedStringWithOptions:0];
    return [NSString stringWithFormat:
        @"exec /bin/sh -c 'command -v python3 >/dev/null 2>&1 || exit 127; "
         "exec python3 -I -c \"import sys,base64;exec(base64.b64decode(sys.argv[1]))\" \"$@\"' "
         "cube %@ %@",code,[query base64EncodedStringWithOptions:0]];
}

} // namespace cube
