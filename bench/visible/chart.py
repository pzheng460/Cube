"""Regenerate a self-contained comparison from the visible-window captures."""
import argparse
import gzip
import json
import math
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

sys.dont_write_bytecode = True
from report import summary

ROOT = Path(__file__).resolve().parents[2]
MODES = ("solid", "glass", "photo", "alac-solid", "alac-glass")
SCENES = {
    "mixed": ("idle", "busy", "fixed", "saturation"),
    "typing": ("idle", "busy"),
    "scroll": ("fixed", "saturation"),
    "long": ("fixed", "saturation"),
    "ssh": ("ssh",), "ssh5": ("ssh5",), "ssh-tmux": ("ssh-tmux",),
    "throughput": ("throughput",),
}


def captures(folder):
    records = []
    for path in sorted(folder.glob("*.json.gz")):
        with gzip.open(path, "rt") as stream:
            r = json.load(stream)
        mode, task = r["name"], r["task"]
        if mode not in MODES or task not in SCENES:
            raise ValueError(f"{path.name} has unknown mode or task")
        out, series = summary(r)
        # Report missing callback IDs over the complete launch. Slow intervals,
        # missing input markers and absent callbacks are different observations.
        if not mode.startswith("alac") and task != "throughput":
            indices = defaultdict(set)
            for event in r["trace"]:
                tag, sep, rest = event.partition(",")
                if sep and tag in ("submit", "present"):
                    index, _, value = rest.partition(",")
                    indices[tag].add(int(index))
                    if tag == "present" and int(value) > 0:
                        indices["timed"].add(int(index))
            out["missing"] = len(indices["submit"] - indices["present"])
            out["untimed"] = len((indices["submit"] & indices["present"]) - indices["timed"])
            out["sent"] = len(indices["submit"])
        records.append((mode, task, int(r["round"]), out, series))
    if not records:
        raise ValueError(f"No *.json.gz measurements in {folder}")
    return records


def stats(samples, threshold=None):
    v = sorted(samples)
    out = {"n": len(v)}
    if v:
        out.update(med=round(median(v), 4), p95=round(v[math.ceil(.95 * len(v))-1], 4),
                   worst=round(v[-1], 4))
    if threshold is not None:
        out["over"] = sum(x >= 12 if threshold == 12 else x > threshold for x in v)
        # Reduce the SVG only, keeping all spikes. All statistics use raw data.
        step = max(1, math.ceil(len(v) / 640))
        out["step"] = step
        out["peaks"] = [max(samples[i:i+step]) for i in range(0, len(v), step)]
    return out


def aggregate(records):
    groups = defaultdict(list)
    for mode, task, number, out, series in records:
        style = mode.removeprefix("alac-")
        app = "Alacritty" if mode.startswith("alac") else "Cube"
        for scene in SCENES[task]:
            if scene in ("fixed", "saturation") and scene + "_submit" not in series:
                continue
            key = "long_" + scene if task == "long" else scene
            groups[style, key, app].append((out, series))
    result = {}
    for (style, key, app), runs in groups.items():
        scene = key.removeprefix("long_")
        row = result.setdefault(style, {}).setdefault(key, {}).setdefault(app, {})
        row.update(runs=len(runs), visible=sum(bool(o["visible"]) for o, _ in runs))

        def values(name):
            return [x for _, series in runs for x in series.get(name, [])]

        if scene == "throughput":
            for k in ("ascii", "lines", "color", "utf8", "tui", "rtt"):
                row[k] = stats(values(k))
            continue
        scrolling = scene in ("fixed", "saturation")
        if scrolling:
            row["rate"] = median(o[scene + "_MiBs"] for o, _ in runs)
            if app == "Cube":
                row["missing"] = sum(o["missing"] for o, _ in runs)
                row["untimed"] = sum(o["untimed"] for o, _ in runs)
                row["sent"] = sum(o["sent"] for o, _ in runs)
        else:
            row["expected"] = len(runs) * (40 if scene in ("idle", "busy") else 80)
            row["arrival"] = stats(values(scene + "_send"))
        for stage in ("submit", "display") if app == "Cube" else ("submit",):
            name = scene + "_" + stage
            samples = values(name)
            st = stats(samples, (12.5 if scrolling else 12) if stage == "display" else None)
            if scrolling:
                st["fps"] = median(o[name][0] for o, _ in runs if name in o) if any(name in o for o, _ in runs) else 0
                st["long"] = sum(x > 12.5 for x in samples)
                st["longer"] = sum(x > 16.8 for x in samples)
            else:
                st["missing"] = row["expected"] - st["n"]
            row[stage] = st
    return result


def render(folder):
    data = captures(folder)
    views = {"all": aggregate(data)}
    for n in sorted({r[2] for r in data}):
        views[str(n)] = aggregate([r for r in data if r[2] == n])
    payload = json.dumps(views, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return PAGE.replace("__MEASUREMENTS__", payload.replace("<", r"\u003c"))


PAGE = r"""<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Cube · 可见窗口性能实测</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f2f5f5;color:#172c32;font:14px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;font-variant-numeric:tabular-nums}
main{width:min(1100px,94%);margin:auto;padding:25px 0 45px}button,select{color:inherit;font:inherit;cursor:pointer;border:0}button{background:transparent;padding:7px 16px;border-radius:8px;font-weight:550}button:hover{background:#e2e9e9}button:focus-visible,select:focus-visible{outline:3px solid #37bea5;outline-offset:2px}
header,.row,nav,.brand,.options,.facts,.tools{display:flex;align-items:center;gap:12px;flex-wrap:wrap}
header,.row,nav{justify-content:space-between}header{padding-bottom:20px}.brand{font-size:24px;letter-spacing:-.6px;font-weight:700}.brand span{font-size:16px;color:#55686e;border-left:1px solid #cad5d7;padding-left:13px;font-weight:500}
select{background:white;border-radius:8px;border:1px solid #d5dddd;padding:7px 10px}.options{gap:4px}.options button[aria-pressed=true]{color:#fff;background:#164844}
nav{border-bottom:1px solid #d3dcde;margin-bottom:18px;padding-bottom:15px}nav button{font-size:15px}
article{background:white;border:1px solid #dae2e3;border-radius:16px;margin:15px 0;padding:20px 24px;box-shadow:0 3px 7px #11333704}
h1,h2,p{margin:0}h1{font-size:23px;letter-spacing:-.4px}h2{font-size:18px;font-weight:650}p,.muted,small,summary,footer{color:#5a7075}p{margin-top:5px}.muted,summary,footer,small{font-size:13px}
.picker{background:#e1e8e8;border-radius:10px;padding:4px}.picker button{padding:5px 13px}.picker button[aria-pressed=true]{color:#143b3b;background:#fff;box-shadow:0 1px 4px #2a45451a}
.badge{color:#116955;background:#e1f5ee;padding:4px 10px;border-radius:6px;font-weight:550;font-size:12px}.warn{color:#ac481b;background:#fff1df}.cube{--c:#118071}.alac{--c:#6452ba}
.dot{display:inline-block;background:var(--c);width:9px;height:9px;border-radius:50%;margin-right:8px}
.grid{overflow:auto}table{width:100%;border-collapse:collapse;white-space:nowrap;margin:12px 0 5px}th,td{text-align:right;padding:10px 8px;border-bottom:1px solid #e9eeee}th{font-weight:500;color:#64777b;font-size:12px}td{font-size:15px}th:first-child,td:first-child{text-align:left;padding-left:0}td:last-child,th:last-child{padding-right:0}td:first-child{font-weight:600}tr:last-child td{border-bottom:0}
.bar{display:flex;align-items:center;justify-content:flex-end;gap:9px;min-width:150px;font-weight:650;color:var(--c)}.bar i{background:#edf1f1;display:block;position:relative;flex:1;height:9px;border-radius:4px;overflow:hidden}.bar b{display:block;height:100%;background:var(--c);border-radius:4px}.bar em{font:inherit;width:66px;text-align:right}
.facts{display:grid;grid-template-columns:repeat(auto-fit,minmax(112px,1fr));padding:14px 0 8px;gap:10px}.fact strong{display:block;font-size:22px;line-height:1.4}.fact:first-child strong{color:#0a806f}.loss{color:#b44515;font-weight:650}.plot svg{width:100%;height:170px;display:block;overflow:visible}
details{padding:9px 0}summary{cursor:pointer}footer{border-top:1px solid #d7e0e1;margin-top:13px;padding-top:13px}
@media(max-width:690px){article{padding:15px}.brand{font-size:21px}.brand span{font-size:14px}button,.picker button{padding:5px 9px}.facts{grid-template-columns:repeat(3,1fr)}.fact strong{font-size:18px}.row{gap:7px}h1{font-size:20px}.plot svg{height:135px}.options{gap:2px}}
</style></head>
<body><main>
<header><div class="brand"><svg width="32" height="34" viewBox="0 0 32 34" fill="none" stroke="#115750" stroke-width="2" stroke-linejoin="round"><path d="M16 2 30 10V25L16 32 2 25V10ZM2 10 16 18 30 10M16 18V32M9 6 23 14V21"/></svg>Cube<span>可见窗口性能实测</span></div>
<div class="tools"><div class="options picker" id="styles" role="group" aria-label="窗口背景"></div><select id="round" aria-label="采集轮次"></select></div></header>
<nav><div class="options" id="tabs" role="group" aria-label="测试项目"></div><div class="muted">108 × 32　·　Menlo 14 pt　·　内置屏幕</div></nav>
<div class="row"><div class="options picker" id="cases" role="group" aria-label="测试场景"></div><span id="quality"></span></div>
<div id="view" aria-live="polite"></div>
<footer><div id="scope"></div>
<details><summary>如何解读这些数据</summary>
<p>输入从应用内文本分发开始，按编号匹配子进程接收、首个含该编号的提交和 Cube 的 Metal 呈现时间。未匹配样本计入缺失数，不以零延迟补入分位数。Alacritty 记录 OpenGL 交换缓冲前的时间，没有等价的呈现时间。</p>
<p>滚动去除开头 250 ms 和结尾 100 ms。相同时间戳合并，若同一呈现时间对应多个不同编号则排除。连续相同的画面编号只计一次。帧率与数据率取各轮中位数，帧间隔只在同轮内计算。回调缺失与呈现时间为零分开计数，范围包括整次启动的预热和结束阶段。</p>
<p>其他分位数合并所选轮次的有效样本。P95 使用最近秩。可见性以窗口定位稳定后的窗口边界与遮挡采样判定，未通过的记录仍参与统计。结果不包含物理键盘与屏幕像素响应时间。</p>
</details></footer>
</main>
<script>
'use strict';
const data=__MEASUREMENTS__;
const get=id=>document.getElementById(id);
const styles={solid:'纯色',glass:'玻璃',photo:'壁纸'};
const sections={input:'输入延迟',scroll:'滚动节奏',speed:'吞吐量'};
const labels={
 input:{idle:'本地空闲',busy:'本地忙碌',ssh:'SSH',ssh5:'SSH · 5 ms', 'ssh-tmux':'SSH + tmux'},
 scroll:{fixed:'限速',saturation:'不限速',long_fixed:'长测 · 限速',long_saturation:'长测 · 不限速'},
 speed:{throughput:'PTY'}
};
let style='solid',section='input',scene='idle';
const fmt=(n,d=2)=>n==null?'—':n.toFixed(d);
const fact=(title,v)=>'<div class="fact"><small>'+title+'</small><strong>'+v+'</strong></div>';
const bad=x=>x?'<span class="loss">'+x+'</span>':'0';
const names=group=>['Cube','Alacritty'].filter(name=>group[name]);
const badge=name=>'<span class="'+(name==='Cube'?'cube':'alac')+'"><i class="dot"></i>'+name+'</span>';
function buttons(id,labels,value,valid,update){
 const keys=Object.keys(labels).filter(valid);
 if(!keys.includes(value))value=keys[0];
 get(id).innerHTML=keys.map(k=>'<button data-key="'+k+'" aria-pressed="'+(k===value)+'">'+labels[k]+'</button>').join('');
 for(const b of get(id).querySelectorAll('button')) b.onclick=()=>{update(b.dataset.key);draw();get(id).querySelector('[aria-pressed=true]').focus({preventScroll:true})};
 return value;
}
function table(head,rows){
 return '<div class="grid"><table><thead><tr>'+head.map(h=>'<th>'+h+'</th>').join('')+'</tr></thead><tbody>'+rows.map(row=>'<tr>'+row.map(v=>'<td>'+v+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>';
}
function bar(app,x,top){
 return '<div class="bar '+(app==='Cube'?'cube':'alac')+'"><i><b style="width:'+((x||0)/Math.max(top,.00001)*100)+'%"></b></i><em>'+fmt(x)+'</em></div>';
}
function graph(s,threshold,caption){
 if(!s.n)return '<p>没有可绘制的呈现样本。</p>';
 const v=s.peaks,w=960,h=124,top=Math.max(...v,threshold*1.25),step=w/v.length;
 const y=t=>h*(1-t/top);
 const over=n=>threshold===12?n>=12:n>threshold;
 const peak=v.map((n,i)=>'<rect x="'+((i+.07)*step).toFixed(2)+'" y="'+y(n).toFixed(2)+'" width="'+(.86*step).toFixed(2)+'" height="'+(h-y(n)).toFixed(2)+'" fill="'+(over(n)?'#cd632e':'#168977')+'"><title>样本 '+(i*s.step+1)+(s.step>1?'–'+Math.min(s.n,(i+1)*s.step):'')+' · '+fmt(n,3)+' ms</title></rect>').join('');
 return '<div class="plot"><svg viewBox="0 0 960 154" role="img" aria-label="'+caption+'" preserveAspectRatio="none"><path d="M0 124H960 M0 0H960" stroke="#dce4e3"/>'+peak+'<path d="M0 '+y(threshold)+' H960" stroke="#ae5526" stroke-width="1.4" stroke-dasharray="6 4"/><text y="145" fill="#576f76" font-size="13">1</text><text x="960" text-anchor="end" y="145" fill="#576f76" font-size="13">'+s.n+'</text></svg></div><small>'+caption+'，纵轴 0–'+fmt(top)+' ms，虚线 '+threshold+' ms。'+(s.step>1?'每 '+s.step+' 个相邻样本取最高值绘图，分位数使用全部样本。':'')+'</small>';
}
function input(g){
 const apps=names(g), top=Math.max(...apps.map(a=>g[a].submit.p95||0));
 let h='<article><h1>输入到提交</h1><p>单位为毫秒，越低越快。色条表示同场景的 P95。</p>';
 h+=table(['终端','子进程接收 P50','提交 P50','提交 P95','最慢提交','未匹配 / 输入'],apps.map(a=>{
   const r=g[a],s=r.submit;return [badge(a),fmt(r.arrival.med),fmt(s.med),bar(a,s.p95,top),fmt(s.worst),bad(s.missing)+' / '+r.expected];
 }));
 h+='</article>';
 if(!g.Cube)return h;
 const c=g.Cube,d=c.display;
 return h+'<article><div class="row"><h2>输入到实际呈现</h2><span class="badge">Cube · Metal</span></div><p>Alacritty 没有等价的呈现时间，不能把提交耗时当作上屏耗时。</p><div class="facts">'+fact('P50 · ms',fmt(d.med))+fact('P95 · ms',fmt(d.p95))+fact('最慢 · ms',fmt(d.worst))+fact('达到 12 ms',d.over+' / '+d.n)+fact('未匹配 / 输入',bad(d.missing)+' / '+c.expected)+'</div>'+graph(d,12,'按采集顺序排列已匹配的输入')+'</article>';
}
function scrolling(g){
 const apps=names(g), top=Math.max(...apps.map(a=>g[a].submit.p95||0));
 let h='<article><h1>滚动提交节奏</h1><p>提交帧率按变化的画面编号计数。色条表示 P95 帧间隔，单位为毫秒。</p>';
 h+=table(['终端','MiB/s','提交 FPS','提交间隔 P95','最长间隔','超过 12.5 ms'],apps.map(a=>{
   const r=g[a],s=r.submit;
   return [badge(a),fmt(r.rate),fmt(s.fps),bar(a,s.p95,top),fmt(s.worst),s.long+' / '+s.n];
 }));
 h+='</article>';
 if(!g.Cube)return h;
 const c=g.Cube,d=c.display;
 return h+'<article><div class="row"><h2>实际呈现节奏</h2><span class="badge">Cube · Metal</span></div><p>按 Metal 呈现时间去重。Alacritty 只记录了提交。</p><div class="facts">'+fact('呈现 FPS',fmt(d.fps))+fact('间隔 P95 · ms',fmt(d.p95))+fact('最长间隔 · ms',fmt(d.worst))+fact('超过 12.5 ms',d.long)+fact('超过 16.8 ms',d.longer)+'</div>'+graph(d,12.5,'按采集顺序排列帧间隔')+'<p>整次启动共提交 '+c.sent+' 帧，其中 '+bad(c.missing)+' 帧未收到回调，'+bad(c.untimed)+' 帧的回调时间为零。这些计数不能直接换算为屏幕掉帧数。</p></article>';
}
function speed(g){
 const apps=names(g), jobs={ascii:'连续 ASCII',lines:'逐行日志',color:'彩色日志',utf8:'多语言 UTF-8',tui:'局部重绘'};
 const top=Math.max(...apps.flatMap(a=>Object.keys(jobs).map(k=>g[a][k].med||0)));
 return '<article><h1>PTY 吞吐量</h1><p>从写入到收到最后一次光标位置响应。单位为 MiB/s，越高越快。</p>'+table(['负载',...apps.map(badge)],Object.entries(jobs).map(([k,title])=>[title,...apps.map(a=>bar(a,g[a][k].med,top))]))+'</article><article><h2>短请求往返</h2><p>单位为微秒。统计光标查询的响应，不涉及屏幕呈现。</p>'+table(['终端','中位数','P95','最慢','样本'],apps.map(a=>{const r=g[a].rtt;return [badge(a),fmt(r.med),fmt(r.p95),fmt(r.worst),r.n]}))+'</article>';
}
function draw(){
 const round=data[get('round').value];
 style=buttons('styles',styles,style,k=>round[k],k=>style=k);
 const scope=round[style];
 section=buttons('tabs',sections,section,k=>Object.keys(labels[k]).some(s=>scope[s]),k=>section=k);
 scene=buttons('cases',labels[section],scene,k=>scope[k],k=>scene=k);
 const group=scope[scene],apps=names(group);
 const count=apps.reduce((a,k)=>a+group[k].runs,0), ok=apps.reduce((a,k)=>a+group[k].visible,0);
 get('quality').innerHTML='<span class="badge '+(count===ok?'':'warn')+'">可见性通过 '+ok+' / '+count+' 次启动</span>';
 get('view').innerHTML=({input,scroll:scrolling,speed})[section](group);
 const notes=[];
 if(style==='glass')notes.push('两款终端的背景不透明度均为 70%，原生模糊算法不同。');
 if(style==='photo')notes.push('壁纸仅测试 Cube。');
 else if(apps.length===1)notes.push('所选场景只有 '+apps[0]+' 的记录。');
 if(scene.startsWith('ssh'))notes.push('SSH 只连接本机回环地址。'+(scene==='ssh5'?'5 ms 指 OpenSSH 按键时序保护的发送间隔，未模拟网络延迟。':''));
 if(scene==='busy')notes.push('后台持续输出约 24 MiB/s。');
 if(scene.endsWith('fixed'))notes.push('目标输入速率为 24 MiB/s。');
 notes.push(apps.map(k=>k+' '+group[k].runs+' 次启动').join('　'));
 get('scope').textContent=notes.join('　');
}
get('round').innerHTML='<option value="all">全部轮次</option>'+Object.keys(data).filter(k=>k!=='all').map(k=>'<option value="'+k+'">轮次 '+k+'</option>').join('');
get('round').onchange=draw;
draw();
</script></body></html>
"""


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?", default=ROOT / "build-visible/results")
    parser.add_argument("output", type=Path, nargs="?", default=ROOT / "build-visible/charts.html")
    args = parser.parse_args()
    args.output.write_text(render(args.folder), encoding="utf-8")
    print(args.output)
