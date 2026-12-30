"""Offline mode comparison. Run with python3 -B bench/modes/report.py [results] [output]."""
import argparse
from collections import defaultdict
import gzip
import hashlib
import json
from pathlib import Path
from statistics import median
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from bench.modes.energy import stats
from bench.visible.check import audit, require, visibility
from bench.visible.report import summary
from bench.visible.summarize import dist

MODES = ("auto", "performance", "efficiency")
KEYS = {"idle":40, "busy":40, "ssh":80}
MS = 1_000_000
COVERAGE = ("usage", "power", "cpu", "gpu")
MIN_COVERAGE = .90


def trial(r, source, digest):
    mode, task = r["mode"], r["task"]
    require(r["name"] == "solid" and task in ("mixed","ssh"), "expected solid mixed or SSH")
    require(r["mode_id"] == MODES.index(mode) and r["config"].get("performanceMode","auto") == mode,
            "mode and configuration disagree")
    ticks, gap, tail, cipher, count, missing, misses = audit(r)
    out, series = summary(r)
    events = defaultdict(list)
    for line in r["trace"]:
        tag, *fields = line.split(",")
        events[tag].append(tuple(map(int, fields)))
    keys = dict(events["key"])
    require(len(events["mode"])==1 and events["mode"][0][0]==r["mode_id"] and
            r["begin"]<=events["mode"][0][1]<keys[1], "invalid live scheduler trace")
    require(not r.get("timeout") and not r.get("exit_code"), "unsuccessful terminal launch")
    pty = r["pty"]
    rx = pty["arrivals"]
    gpu = {i:duration/MS for i,duration,_ in events["gpu"]}
    if task == "mixed":
        a, b = pty["quiet"]
        require(b-a >= 2500*MS and b <= keys[1], "quiet period too short or overlaps input")
        visibility(r, a, b)
        windows = dict(static=(a,b), idle=(keys[1],rx[39]), busy=(keys[41],rx[-1]))
        for phase in ("fixed","saturation"):
            lo, hi, _ = pty[phase]
            windows[phase] = (lo+250*MS,hi-100*MS)
    else:
        windows = dict(ssh=(keys[1],rx[-1]))
    record = dict(mode=mode, task=task, round=r["round"], source=source, sha256=digest,
                  binary_sha256=r["sha256"], mode_id=r["mode_id"], attempt=r.get("attempt",1),
                  sampler_exit=r.get("sampler_exit"), visible=out["visible"], visibility_samples=ticks,
                  max_visibility_gap_ns=gap, shutdown_gaps=tail, keys=count, cipher=cipher or None,
                  missing=missing, misses=misses, windows_ns=windows, callbacks=out["callbacks"],
                  present_zero=sum(not t for i,t in events["present"]))
    parts = {}
    for scene, (lo,hi) in windows.items():
        u = stats(r.get("usage") or [], r.get("power") or [], lo, hi)
        ids = [i for i,_,t,_ in events["submit"] if lo<=t<hi]
        parts[scene] = dict(usage=u, dt=hi-lo, series=series, out=out, submissions=len(ids),
                            gpu=[gpu[i] for i in ids if i in gpu])
    return record, parts


def resources(parts):
    duration = sum(p["dt"] for p in parts)
    submits = sum(p["submissions"] for p in parts)
    u = dict(seconds=duration/1e9, submissions=submits, submissions_s=round(1e9*submits/duration,6),
             gpu_ms=dist(d for p in parts for d in p["gpu"]))
    for domain in (*COVERAGE,"ane"):
        cov, n = domain+"_coverage", domain+"_samples"
        u[cov] = sum(p["dt"]*p["usage"][cov] for p in parts)/duration
        u[n] = sum(p["usage"][n] for p in parts)
    for k in ("cpu_pct","phys_mib","process_w","cpu_w","gpu_w","ane_w"):
        domain = k[:-2] if k in ("cpu_w","gpu_w","ane_w") else "usage"
        pairs = [(p["usage"][k], p["dt"]*p["usage"][domain+"_coverage"]) for p in parts
                 if p["usage"][k] is not None]
        ns = sum(dt for _,dt in pairs)
        u[k] = round(sum(x*dt for x,dt in pairs)/ns,6) if ns else None
    u["min_coverage"] = min(p["usage"][k+"_coverage"] for k in COVERAGE for p in parts)
    u["coverage_ok"] = u["min_coverage"] >= MIN_COVERAGE
    return u


def aggregate(rows):
    grouped = defaultdict(lambda:defaultdict(list))
    for record, parts in rows:
        for scene,p in parts.items():
            grouped[record["mode"]][scene].append(p)
    result = {}
    for mode,scenes in grouped.items():
        result[mode] = {}
        for scene,parts in scenes.items():
            row = dict(runs=len(parts),usage=resources(parts))
            result[mode][scene] = row
            if scene == "static":
                continue
            echo = scene in KEYS
            if not echo:
                row["mib_s"] = round(median(p["out"][scene+"_MiBs"] for p in parts),3)
            for stage in (("send","submit","after_rx","display") if echo else ("submit","display")):
                name = scene+"_"+stage
                v = [x for p in parts for x in p["series"].get(name,[])]
                if echo:
                    total = KEYS[scene]*len(parts)
                    row[stage] = dict(**dist(v), total=total, missing=total-len(v), ge12=sum(x>=12 for x in v))
                else:
                    row[stage] = dict(fps=round(median(p["out"][name][0] for p in parts),3),
                        interval_ms=dict(**dist(v),gt12_5=sum(x>12.5 for x in v),gt16_8=sum(x>16.8 for x in v)))
    return result


def combine(rows):
    by_round = defaultdict(list)
    runs = []
    seen = set()
    for record, parts in rows:
        key = record["mode"],record["task"],record["round"]
        require(key not in seen, f"duplicate capture {key}")
        seen.add(key)
        by_round[record["round"]].append((record,parts))
        scenes = aggregate([(record,parts)])[record["mode"]]
        runs.append(dict(**record, scenes=scenes, coverage_ok=all(s["usage"]["coverage_ok"] for s in scenes.values())))
    require(runs, "no *.json.gz files")
    missing = [dict(mode=m,task=t,round=i) for i in sorted(by_round) for m in MODES
               for t in ("mixed","ssh") if (m,t,i) not in seen]
    return dict(version=1, modes=aggregate(rows), runs=runs, missing_runs=missing,
                rounds={str(i):aggregate(by_round[i]) for i in sorted(by_round)},
                coverage_threshold=MIN_COVERAGE, coverage_ok=all(r["coverage_ok"] for r in runs),
                same_binary=len({r["binary_sha256"] for r in runs})==1,
                notes=["All echo and interval quantiles pool matched samples. Nearest rank P95. FPS and MiB/s use run medians.",
                       "Static is the quiet window. Input resources span first key to last receipt per phase. Scroll drops first 250 and final 100 ms.",
                       "Usage means are weighted by sensor-covered time. Missing sensors are null. Coverage checks each run separately.",
                       "process_w is the process CPU energy attribution. cpu_w and gpu_w cover all processes. Never sum the three."])


def build(folder):
    rows = []
    for path in sorted(folder.glob("*.json.gz")):
        try:
            raw = path.read_bytes()
            rows.append(trial(json.loads(gzip.decompress(raw)), path.name, hashlib.sha256(raw).hexdigest()))
        except Exception as e:
            raise ValueError(f"{path}: {e}") from e
    return combine(rows)


def render(data):
    payload = json.dumps(data,ensure_ascii=False,allow_nan=False,separators=(",",":"))
    return PAGE.replace("__DATA__",payload.replace("<",r"\u003c"))


PAGE = r"""<!doctype html>
<html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Cube · 性能与功耗</title>
<style>
*{box-sizing:border-box}body{margin:0 auto;max-width:1140px;padding:28px 22px;background:#f0f4f4;color:#182d37;font:14px/1.6 system-ui,"PingFang SC",sans-serif;font-variant-numeric:tabular-nums}
header,nav,.row{display:flex;justify-content:space-between;gap:10px;align-items:center;flex-wrap:wrap}
h1,h2,p{margin:0}h1{font-size:24px;letter-spacing:-.5px}h1 span{color:#007964}h2{font-size:18px}p,small,details{color:#526970;margin:5px 0;font-size:13px}
nav{justify-content:flex-start;margin:20px 0 12px;gap:4px}button,select{cursor:pointer;color:inherit;font:inherit;border:1px solid #d6e3e6;background:white;padding:7px 12px;border-radius:9px}
button{background:transparent;border-color:transparent;font-weight:550}button:hover{background:#dde9e8}button[aria-pressed=true]{color:white;background:#154e49}
article{margin:13px 0;background:white;padding:18px 22px;border:1px solid #dce5e6;border-radius:16px}
.grid{overflow:auto}table{border-collapse:collapse;width:100%;white-space:nowrap;margin-top:12px}td,th{padding:9px 8px;text-align:right}th{font-size:12px;font-weight:500;color:#5b7179}td{border-top:1px solid #eaf0f0;font-size:15px}
td:first-child,th:first-child{text-align:left;padding-left:0}td:first-child{font-weight:600;color:var(--c)}
.bar{display:flex;align-items:center;gap:8px;justify-content:flex-end;color:var(--c);font-weight:600;min-width:154px}.bar i{background:#eff3f4;flex:1;min-width:88px;border-radius:4px;overflow:hidden}.bar b{display:block;background:var(--c);height:9px}.bar span{min-width:55px}
.tag{display:inline-block;border-radius:6px;padding:4px 8px;font-size:12px;background:#e0f3eb;color:#116955}.warn{color:#ad431c;background:#ffeddc}summary{cursor:pointer;font-weight:600}details{margin-top:18px}
@media(max-width:650px){body{padding:16px 10px}article{padding:14px}button,select{padding:6px 8px}h1{font-size:21px}td{font-size:14px}}
</style>
<header><div><h1><span>Cube</span>　性能与功耗</h1><small>纯色窗口　·　108 × 32　·　内置 120 Hz 屏幕</small></div>
<div class="row"><select id="mode" aria-label="模式"><option value="all">对比全部模式</option></select><select id="round" aria-label="轮次"><option value="all">全部轮次</option></select></div></header>
<nav id="cases" aria-label="测试场景"></nav>
<div class="row"><p id="note"></p><div id="quality"></div></div>
<main id="content" aria-live="polite"></main>
<details><summary>采样方式与可比性</summary>
<p>回显从应用分发按键开始，按输入编号匹配子进程接收、提交、Metal 实际呈现。没有测量物理键盘或面板像素响应。P95 取最近秩，合并轮次按已匹配样本计算，缺失项不补零。</p>
<p>输入资源从每段首键计到子进程收到末键。滚动排除开头 250 ms 和末尾 100 ms，按有效呈现时间去重，只计画面编号变化。帧率和吞吐量取每轮中位数，间隔在轮内计算后合并。长间隔不能直接换算为丢帧数。</p>
<p>每轮按进程和芯片传感器各自的采样覆盖时长加权。覆盖率为所选各轮进程、芯片 CPU 和 GPU 中的最低值。低于 90% 时标记警告，读数缺失显示为 —。进程 CPU 以单核为 100%。每秒提交数包含重复提交，可以反映重绘开销。</p>
</details>
<script>
'use strict';
const D=__DATA__, $=id=>document.getElementById(id);
const modes={auto:'Auto',performance:'Performance',efficiency:'Efficiency'},colors={auto:'#087e70',performance:'#6554bb',efficiency:'#b2561c'};
const scenes={static:'静止',idle:'空闲输入',busy:'忙碌输入',ssh:'SSH 输入',fixed:'限速滚动',saturation:'不限速滚动'};
const notes={static:'无键入、无滚动，观察静止开销。',idle:'连续输入，后台没有日志负载。',busy:'输入期间后台持续输出，目标 24 MiB/s。',ssh:'仅通过本机回环 SSH，不含广域网延迟。',fixed:'目标每秒写入 24 MiB。',saturation:'连续写入 300 MiB，取消人为限速。'};
const stages={display:'输入到实际呈现',submit:'输入到提交',send:'输入到子进程接收',after_rx:'子进程接收到实际呈现'};
const fmt=(v,n=2)=>v==null?'—':v.toFixed(n);
const opt=(v,s)=>'<option value="'+v+'">'+s+'</option>';
const tag=(value,ok)=>'<span class="tag '+(ok?'':'warn')+'">'+value+'</span>';
let scene='idle', stage='display';
function draw(){
 const data=$('round').value==='all'?D.modes:D.rounds[$('round').value];
 const list=Object.keys(modes).filter(m=>data[m]&&($('mode').value==='all'||$('mode').value===m));
 const possible=Object.keys(scenes).filter(k=>list.some(m=>data[m][k]));
 $('cases').innerHTML=possible.map(k=>'<button data-key="'+k+'">'+scenes[k]+'</button>').join('');
 if(!possible.length){$('content').innerHTML='<article>该模式本轮暂无记录。</article>';$('note').textContent='';$('quality').innerHTML='';return}
 if(!possible.includes(scene))scene=possible[0];
 for(const b of $('cases').querySelectorAll('button')){
   b.setAttribute('aria-pressed',String(b.dataset.key===scene));
   b.onclick=()=>{scene=b.dataset.key;draw();$('cases').querySelector('[aria-pressed=true]').focus({preventScroll:true})};
 }
 const names=list.filter(m=>data[m][scene]), rows=names.map(m=>data[m][scene]), use=rows.map(r=>r.usage);
 const coverage=Math.min(...use.map(u=>u.min_coverage));
 $('note').textContent=notes[scene];
 $('quality').innerHTML=tag('可见性通过 '+rows.reduce((n,r)=>n+r.runs,0)+' 次启动',true)+' '+tag('最低覆盖 '+fmt(100*coverage,1)+'%',coverage>=D.coverage_threshold);
 function grid(head,values){
   return '<div class="grid"><table><thead><tr><th>模式</th>'+head.map(h=>'<th>'+h+'</th>').join('')+'</tr></thead><tbody>'+names.map((m,i)=>'<tr style="--c:'+colors[m]+'"><td>'+modes[m]+'</td>'+values(rows[i],use[i]).map(v=>'<td>'+v+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>';
 }
 function bar(values,v,n=2){
   const max=Math.max(.000001,...values);
   return '<div class="bar"><i><b style="width:'+(100*(v||0)/max)+'%"></b></i><span>'+fmt(v,n)+'</span></div>';
 }
 let html='';
 if(rows[0].send){
   html='<article><div class="row"><h2>回显延迟 · ms</h2><select id="stage" aria-label="计时阶段">'+Object.keys(stages).map(k=>opt(k,stages[k])).join('')+'</select></div>';
   html+=grid(['匹配 / 总数','P50','P95','最长','≥ 12 ms'],r=>{
     const v=r[stage];return [tag(v.n+' / '+v.total,v.n===v.total),fmt(v.p50),bar(rows.map(t=>t[stage].p95),v.p95),fmt(v.max),v.ge12];
   })+'</article>';
 }else if(rows[0].display){
   html='<article><h2>滚动 · Metal 实际呈现</h2>'+grid(['MiB/s','呈现 FPS','间隔 P95 · ms','最长 · ms','> 12.5 ms','> 16.8 ms'],r=>{
     const v=r.display.interval_ms;return [fmt(r.mib_s),fmt(r.display.fps),bar(rows.map(t=>t.display.interval_ms.p95),v.p95),fmt(v.max),v.gt12_5,v.gt16_8];
   })+'</article>';
 }
 html+='<article><h2>功率 · W</h2><p>整机芯片域包含其他进程。Cube 归属值与芯片域有重叠，三列请勿相加。每列分别缩放。</p>'+grid(['Cube 进程 CPU 归属','整机 CPU 域','整机 GPU 域'],(r,u)=>['process_w','cpu_w','gpu_w'].map(k=>bar(use.map(t=>t[k]),u[k],3)))+'</article>';
 html+='<article><h2>Cube 进程与绘制</h2>'+grid(['CPU · %','物理内存 · MiB','提交 / 秒','GPU 耗时 P95 · ms','轮数'],(r,u)=>[fmt(u.cpu_pct),fmt(u.phys_mib),bar(use.map(t=>t.submissions_s),u.submissions_s),fmt(u.gpu_ms.p95,3),r.runs])+'<p>提交包含重复绘制。实际呈现按 Metal 记录单独统计。</p></article>';
 if(names.length!==list.length||D.missing_runs.length||!D.same_binary)html+='<p>本批次存在缺测或不同构建，请核对各模式的轮数和来源。</p>';
 $('content').innerHTML=html;
 if(rows[0].send){$('stage').value=stage;$('stage').onchange=()=>{stage=$('stage').value;draw();$('stage').focus({preventScroll:true})}}
}
$('mode').innerHTML+=Object.keys(modes).map(k=>opt(k,modes[k])).join('');
$('round').innerHTML+=Object.keys(D.rounds).map(k=>opt(k,'轮次 '+k)).join('');
$('mode').onchange=$('round').onchange=draw;
draw();
</script></html>
"""


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("results",type=Path,nargs="?",default=ROOT/"build-modes/results")
    cli.add_argument("output",type=Path,nargs="?",default=ROOT/"build-modes/report")
    args = cli.parse_args()
    data = build(args.results)
    html = render(data)
    args.output.mkdir(parents=True,exist_ok=True)
    (args.output/"summary.json").write_text(json.dumps(data,ensure_ascii=False,allow_nan=False,indent=2)+"\n", encoding="utf-8")
    (args.output/"charts.html").write_text(html,encoding="utf-8")
    print(len(data["runs"]), "launches; coverage ok:", data["coverage_ok"], "missing:", data["missing_runs"])
