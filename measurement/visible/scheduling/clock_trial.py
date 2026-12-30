from pathlib import Path
import sys
sys.path.insert(0,'bench/visible')
import build
# This archived experiment predates FramePacing.waitForTick. Do not run four
# identical variants if the CLOCKED instrumentation no longer matches.
trigger='    if (_session->demand.urgent() || _pacing.immediate(CACurrentMediaTime()))'
if Path('app/TerminalView.mm').read_text().count(trigger)!=1:
    sys.exit("Historical clock trial requires the original frame scheduler.")
dst=Path('build-visible/clock').resolve()
src=build.stage(Path('.').resolve(),dst)
p=src/'app/TerminalView.mm'
s=p.read_text()
s=s.replace('    bool _acquiring, _interactive;', '''    bool _acquiring, _interactive;
    bool _clocked, _unsync, _prefetch;''')
s=s.replace('    _surface.displaySyncEnabled = YES;', '''    _clocked = getenv("CLOCKED")!=nullptr;
    _unsync = getenv("UNSYNC")!=nullptr;
    _prefetch = getenv("PREFETCH")!=nullptr;
    _surface.displaySyncEnabled = !_unsync;''',1)
s=s.replace('_surface.displaySyncEnabled = YES;', '_surface.displaySyncEnabled = !_unsync;').replace('_surface.displaySyncEnabled = !interactive;', '_surface.displaySyncEnabled = !interactive && !_unsync;')
s=s.replace(trigger,'''    double now=CACurrentMediaTime();
    if (_clocked && !_interactive && !_session->demand.urgent() && _lastDraw && now-_lastDraw<.050) {
        if (_prefetch) [self fetchDrawable:YES];
        return;
    }
    if (_session->demand.urgent() || _pacing.immediate(CACurrentMediaTime()))''')
s=s.replace('    if ([self drawFrame:drawable] && _interactive) [self fetchDrawable:YES];','''    if ([self drawFrame:drawable] && (_interactive || _prefetch)) [self fetchDrawable:YES];''')
p.write_text(s)
build.compile_probe(dst)
