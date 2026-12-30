"""Sequential native PTY benchmark. The stopwatch ends at the final cursor
position response. Called from child.py inside a private PTY.
"""
import os, tty, time, re, json, select
from pathlib import Path

MiB = 1 << 20
size = 24*MiB
trials = 4
cases = ['ascii', 'lines', 'color', 'utf8', 'tui']

def data(name):
    # Common 192 KiB prebuilt buffers. All log records fit the grid.
    rows = []
    for i in range(2048):
        if name == 'ascii':
            rows.append((f'{i:05} '+'0123456789abcdef' * 6)[:96].encode())
            continue
        if name == 'lines':
            s = f'{i:05} GET /status HTTP/1.1 code=200 request=1eac4e66 '
        if name == 'color':
            s = f'{i:05} \033[32mOK\033[0m \033[1;38;5;81mGET\033[0m /status \033[38;2;120;220;170m200\033[0m '
        if name == 'utf8':
            s = f'{i:05} 请求完成 终端模拟器 状态=成功 日本語 한글 café '
        if name == 'tui':
            s = f'\033[{i%28+1};2H\033[2K\033[3{i%7+1}mworker-{i%28:02}\033[0m  {i:05} updating '
            rows.append(s.encode().ljust(96, b'.'))
            continue
        rows.append(s.encode().ljust(94, b'.')+b'\r\n')
    b = b''.join(rows)
    assert len(b) == 192*1024
    return b

def send(view):
    while len(view):
        n = os.write(1, view)
        if n == 0: raise RuntimeError('zero PTY write')
        view = view[n:]

def read_cpr(expected):
    raw = b''
    while len(raw) < 256:
        if not select.select([0],[],[],3)[0]: raise TimeoutError((expected,raw))
        got = os.read(0,128)
        if not got: raise EOFError
        raw += got
        if b'R' in raw:
            end = time.perf_counter_ns()
            if raw != b'\x1b[%d;%dR'%expected: raise RuntimeError('unexpected cursor response')
            return end
    raise RuntimeError('Unexpected response')

def child(path, sequence):
    tty.setraw(0)
    time.sleep(.55)
    cols,rows = os.get_terminal_size(0)
    assert cols>95 and rows>28, (cols,rows)
    send(b'\x1b[?25l\x1b[H\x1b[2J\x1b[6n')
    read_cpr((1,1))
    samples = {k:[] for k in cases}
    content = {k:data(k) for k in cases}
    def run(k, volume):
        send(b'\x1b[0m\x1b[H\x1b[2J\x1b[6n')
        read_cpr((1,1))
        block = content[k]
        assert volume%len(block)==0
        views = tuple(memoryview(block)[i:i+65536] for i in range(0,len(block),65536))
        if k == 'ascii':
            target = (rows,(volume-1)%cols+1+int(volume%cols!=0))
        elif k == 'tui':
            last = block[-96:]
            target = (2047%28+1,2+len(re.sub(rb'\x1b\[[0-9;]*[A-Za-z]',b'',last)))
        else:
            target = (rows,1)
        start = time.perf_counter_ns()
        for _ in range(volume//len(block)):
            for v in views: send(v)
        send(b'\x1b[6n')
        end = read_cpr(target)
        assert (cols,rows) == os.get_terminal_size(0)
        return (volume/MiB)/((end-start)*1e-9)
    for k in cases: run(k,3*MiB)
    for i in range(trials):
        offset = (i+sequence)%len(cases)
        for k in cases[offset:]+cases[:offset]:
            time.sleep(.045)
            samples[k].append(run(k,size))
            Path(path+'.progress').write_text(json.dumps(samples))
    time.sleep(.2)
    lat = []
    for i in range(250):
        time.sleep(.003)
        begin = time.perf_counter_ns()
        send(b'\rX\x1b[6n')
        # All five workloads end in one of two rows. Check the row as well.
        row = (2047%28+1) if k=='tui' else rows
        rt = (read_cpr((row,2))-begin)/1e3
        if i>=10: lat.append(rt)
    send(b'\x1b[?25h')
    Path(path).write_text(json.dumps(dict(cols=cols,rows=rows,samples=samples,rtt_us=lat),indent=1))
