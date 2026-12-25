"""Local CLI for the Studio Resolve Tools bridge. No timeline writes."""
import argparse
import os
import json
from pathlib import Path
import subprocess
import sys
import uuid

LINK = Path.home() / 'Library/Application Support/SPP Resolve Audio/studio-path.txt'
BUNDLED = Path(__file__).resolve().with_name("bridge.py").is_file()
STUDIO = Path(__file__).resolve().parents[3] if BUNDLED else Path(LINK.read_text(encoding='utf-8')) if LINK.is_file() else Path('/Applications/SPP Audio Studio.app')
RESOURCES = STUDIO / 'Contents/Resources'
if not (RESOURCES / 'resolve/bridge.py').is_file():
    RESOURCES = Path('/Applications/SPP Audio Studio.app/Contents/Resources')
BRIDGE = RESOURCES / 'resolve/bridge.py'
PYTHON = RESOURCES / 'runtime/python/bin/python3.11'



def call(payload):
    if not BRIDGE.is_file() or not PYTHON.is_file():
        sys.exit('请安装集成 Resolve Tools 的 SPP Audio Studio 并打开一次达芬奇小组件')
    env = dict(os.environ, SPP_STUDIO_RESOURCES=str(RESOURCES), PYTHONNOUSERSITE='1')
    env.pop('PYTHONHOME', None)
    env.pop('PYTHONPATH', None)
    result = subprocess.run([str(PYTHON),'-B',str(BRIDGE)],input=json.dumps(payload),env=env,
                            capture_output=True, encoding='utf-8')
    if result.returncode:
        sys.exit(result.stderr.strip() or 'Resolve Tools 调用失败')
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action',choices=['status','trim','restore','transcribe','capture','current','io','generate','append','import','useVoice','saveVoice','reuse'])
    parser.add_argument('--project',help='Resolve project UID')
    parser.add_argument('--track',type=int,default=1)
    parser.add_argument('--name',default='',help='Template ID or take filename')
    parser.add_argument('--names',nargs='+')
    parser.add_argument('--text',default='')
    parser.add_argument('--count',type=int,choices=range(1,6),default=1)
    parser.add_argument('--transcript')
    parser.add_argument('--start',type=float)
    parser.add_argument('--end',type=float)
    parser.add_argument('--vocals',action='store_true')
    parser.add_argument('--title',default='')
    a=parser.parse_args()
    d=call({'action':'refresh'})
    if a.action == 'status':
        print(json.dumps({k:d.get(k) for k in ['project','uid','timeline','base','tracks','ref','seconds','originalSeconds','voice','target']},
                         ensure_ascii=False))
        print(json.dumps([{'id':v['id'],'name':v['name']} for v in d['voices']],ensure_ascii=False))
        print(json.dumps([{k:x[k] for k in ('name','seconds','star','imported')} for x in d['rows']],ensure_ascii=False))
        return
    if d['uid']!=a.project:
        sys.exit('请用 status 核对并指定 --project UID')
    if a.vocals and a.action != 'trim':
        sys.exit('--vocals 只适用于 trim')
    if a.action in ('trim','restore','transcribe'):
        if not d.get('originalSeconds'):
            sys.exit('请先取参考音')
        def edit(action):
            return call(dict(action=action,uid=d['uid'],base=d['base'],expectedRef=d['ref'],refID=d.get('refID',''),
                editID=(d.get('edit') or {}).get('id',''),transcript=d['transcript'],
                start=a.start,end=a.end,vocals=a.vocals))
        if a.action != 'transcribe':
            if a.action == 'restore':
                a.start,a.end=0,d['originalSeconds']
            if a.start is None or a.end is None or not 0 <= a.start < a.end <= d['originalSeconds']:
                sys.exit('请按原始参考音的秒数指定 --start 和 --end')
            d=edit('trim')
        if a.action!='restore' or not d['transcript']:
            d=edit('asr')
        print(json.dumps({k:d[k] for k in ['ref','seconds','transcript']},ensure_ascii=False))
        return
    available={x['name'] for x in d['rows']}
    if a.action == 'import' and (not a.names or not set(a.names)<=available):
        sys.exit('请用 --names 指定已生成的文件名')
    if a.action in ('append','reuse') and a.name not in available:
        sys.exit('请用 --name 指定已有文件名')
    if a.action == 'generate' and (not a.text.strip() or a.name):
        sys.exit('请指定 --text，追加旧批次请用 append')
    if a.action == 'saveVoice' and (not a.title.strip() or (a.name and a.name not in available)):
        sys.exit('请指定 --title 及有效的可选文件名')
    job=uuid.uuid4().hex
    result=call(dict(action='generate' if a.action=='append' else a.action,
                     uid=d['uid'],base=d['base'],timeline=d['timeline'],expectedRef=d['ref'],refID=d.get('refID',''),job=job,
                     text=a.text,count=a.count,name=a.name,names=a.names or [],title=a.title,track=a.track,
                     transcript=d['transcript'] if a.transcript is None else a.transcript))
    made=[x for x in result['rows'] if x.get('job')==job]
    print(json.dumps(dict(note=result['note'],ref=result['ref'],seconds=result['seconds'],
                          files=[str(Path(result['base'])/x['name']) for x in made]),ensure_ascii=False))
    if a.action=='import' and not set(a.names)<={x['name'] for x in result['rows'] if x['imported']}:
        sys.exit('部分音频未在 SPPAUDIO 中回读到，请先查 status')
    if a.action in ('append','generate') and len(made)!=(1 if a.action=='append' else a.count):
        sys.exit('返回数量不符，重试前请核对素材库')


if __name__=='__main__':
    main()
