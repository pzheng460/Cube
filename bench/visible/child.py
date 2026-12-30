"""Known foreground markers and a deterministic data stream. Executed in the PTY."""
import sys,tty,termios,select,time,json,traceback,os
from pathlib import Path
from throughput import send,child as throughput
now=time.monotonic_ns
M=1024**2

def run(kind,path,seconds,volume,quiet=False):
    tty.setraw(0)
    info={"grid":list(os.get_terminal_size(0)),"arrivals":[]}
    assert info["grid"]==[108,32],info
    lines=b''.join((b'%06d '%i+b'\033[32mOK\033[0m \033[1;38;5;81mGET\033[0m /status \033[38;2;120;220;170m200\033[0m ').ljust(94,b'.')+b'\r\n' for i in range(32768))
    chunks=[memoryview(lines)[n:n+32768] for n in range(0,len(lines),32768)]
    # The echo may only interrupt a complete log line, never an SGR escape.
    # Keep three writes per 96 KiB, as in the uninterrupted scroll phases.
    block=memoryview(lines)
    whole=[block[p+a:p+b] for p in range(0,len(lines),96*1024)
           for a,b in ((0,32736),(32736,65472),(65472,98304))]
    assert all(len(v)%96==0 and v[-2:]==b'\r\n' for v in whole)
    def check():
        send(b'\033[6n')
        buf=b''
        while b'R' not in buf:
            if not select.select([0],[],[],5)[0]: raise TimeoutError("cursor report")
            buf+=os.read(0,64)
        assert buf==b'\033[32;1R',buf
        return now()
    time.sleep(.55)
    termios.tcflush(0,termios.TCIFLUSH)
    send(b'\033[?25l\033[2J\033[H')
    if quiet:
        # The injection trigger is still absent. Let the initial clear and
        # cursor change settle before measuring a stationary, silent PTY.
        time.sleep(.30)
        begin=now()
        time.sleep(2.5)
        info["quiet"]=[begin,now()]
    if kind not in ('long','scroll'):
        send(b'\033[H900000')
        busy=kind in ('mixed','typing')
        count=written=0
        for i in range(1,81):
            if busy and i==41:
                # The first line remains available for the unique echo number.
                send(b'\033[2;32r\033[32;1H')
                begin=now()
            deadline=now()+4_000_000_000
            while True:
                wait=(deadline-now())*1e-9
                if wait<=0: raise TimeoutError(i)
                active=busy and i>=41
                if active: wait=min(wait,max(0,written/(24*M)-(now()-begin)*1e-9))
                if select.select([0],[],[],wait)[0]:
                    x=os.read(0,1)
                    if x!=b'x': raise ValueError((i,x))
                    info['arrivals'].append(now())
                    send(b'\0337\033[H%06d\0338'%i)
                    break
                if active:
                    chunk=whole[count%len(whole)]
                    send(chunk)
                    written+=len(chunk)
                    count+=1
        if busy:
            info['background']=[begin,now(),written/M]
            info['record_bytes']=96
        time.sleep(.25)
        send(b'\033[r\033[H')
    if kind in ('mixed','scroll','long'):
        def stream(tag,mb,rate):
            send(b'\033[0m\033[H\033[2J')
            time.sleep(.22)
            start=now()
            for i in range(mb*32):
                send(chunks[i%len(chunks)])
                if rate:
                    wait=(i+1)/(rate*32)-(now()-start)*1e-9
                    if wait>0: time.sleep(wait)
            stop=check()
            info[tag]=[start,stop,mb]
            time.sleep(.2)
        stream('fixed',seconds*24,24)
        if volume: stream('saturation',volume,0)
    assert list(os.get_terminal_size(0))==info['grid']
    send(b'\033[?25h')
    path.write_text(json.dumps(info))

if __name__=='__main__':
    kind,out,n,m=sys.argv[1:5]
    if sys.argv[5:] not in ([],["--quiet"]): raise ValueError("unknown argument")
    path=Path(out)
    try:
        if kind=='throughput': throughput(out,int(n))
        else: run(kind,path,int(n),int(m),bool(sys.argv[5:]))
    except Exception:
        path.write_text(json.dumps({"error":traceback.format_exc()}))
        raise
