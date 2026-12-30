"""Offline regression tests. Use a copy of the published traces in memory."""
import gzip
import json
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
from check import audit
from report import summary

DATA = Path(sys.argv.pop(1)) if len(sys.argv)>1 and not sys.argv[1].startswith('-') else (
    Path(__file__).resolve().parents[2]/'measurement/visible/results')


def load(name):
    with gzip.open(DATA/(name+'.json.gz'),'rt') as f:
        return json.load(f)


class Evidence(unittest.TestCase):
    def test_occlusion(self):
        row=load("glass-mixed-1")
        audit(row)
        next(v for v in row['visibility'] if v['reason']=='sample')['overlaps']=1
        with self.assertRaisesRegex(ValueError,'covered'):
            audit(row)

    def test_missing_echo(self):
        row=load("photo-ssh-0")
        audit(row)
        # Hold the previous marker until the stream skips ahead.
        for index,event in enumerate(row['trace']):
            fields=event.split(',')
            if fields[0]=='submit' and fields[2]=='27':
                fields[2]='26'
                row['trace'][index]=','.join(fields)
        missing=audit(row)[-2]
        self.assertTrue(any('27' in m and m.startswith('display=') for m in missing))

    def test_no_plaintext(self):
        row=load("solid-ssh-0")
        audit(row)
        row["ssh"][0]=row["ssh"][0].replace('cipher_in=','cipher_in=none-')
        with self.assertRaisesRegex(ValueError,'cipher'):
            audit(row)

    def test_unambiguous_marker(self):
        row=load('photo-ssh-0')
        def timestamp(index):
            return int(next(e for e in row['trace'] if e.startswith(f'key,{index},')).split(',')[-1])
        a,b=timestamp(1),timestamp(2)
        row['trace']=[e for e in row['trace'] if not e.startswith(('submit,','present,','gpu,'))]
        # Two distinct contents at the same presentation time are ambiguous.
        row['trace'] += [f'submit,1,1,{a},1',f'submit,2,2,{b},1',
                         f'present,1,{b+100}',f'present,2,{b+100}']
        self.assertNotIn("ssh_display", summary(row)[1])
        row['trace'] += [f'submit,3,2,{b+200},1',f'present,3,{b+300}',
                         f'submit,4,2,{b+300},1',f'present,4,{b+600}']
        self.assertEqual(summary(row)[1]['ssh_display'],[0.0003])

    def test_background_and_theme(self):
        for field in ['bad_boundary','wrong_theme','lost_callback']:
            with self.subTest(field=field):
                row=load("glass-mixed-1")
                audit(row)
                if field=='bad_boundary':
                    row['pty'].pop('record_bytes')
                if field=='wrong_theme':
                    row['theme']['mode']='solid'
                if field=='lost_callback':
                    row['trace']=[e for e in row['trace'] if not e.startswith('present,12,')]
                with self.assertRaises(ValueError):
                    audit(row)

    def test_no_fake_opengl_presentation(self):
        row=load("alac-glass-mixed-1")
        audit(row)
        out,_=summary(row)
        self.assertIn('fixed_submit',out)
        self.assertNotIn('fixed_display',out)
        self.assertNotIn('busy_display',out)

if __name__=='__main__':
    unittest.main()
