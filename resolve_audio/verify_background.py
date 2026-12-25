"""Optional integration test. Runs three local takes with a mid-batch reference change in an isolated directory."""
import tempfile,subprocess,shutil,sys
from pathlib import Path
with tempfile.TemporaryDirectory() as d:
 p=Path(d)
 shutil.copy('bridge.py',p/'backend.py')
 shutil.copy(sys.argv[1],p/'reference.wav')
 shutil.copy(sys.argv[2],p/'reference.txt')
 shutil.copy('synth.py',p)
 (p/'bridge.py').write_text('''import json,sys
from pathlib import Path
import backend as b
base=Path(__file__).parent
db=base/'_assets/library.json'
req=json.load(sys.stdin)
state=b.load(db,dict(rows=[]))
if not db.exists():
 b.apply_template(dict(name="Demo",path=base/'reference.wav',text=(base/'reference.txt').read_text(),params={}),db,state)
if req['action']=='generate': b.generate(base,state,req)
if req['action']=='capture':
 with b.tempfile.TemporaryDirectory(dir=db.parent) as tmp:
  staged=Path(tmp)/'other.wav'
  b.extract([(state['ref'],0,1)],staged)
  state.update(ref=str(b.store_ref(staged)),transcript='',params={},voice='')
  b.commit_state(db,state)
if req['action']=='star': b.commit_state(db,state,star=req["name"])
for x in state['rows']: x['imported']=False
print(json.dumps(dict(**state,uid='demo',project='demo',base=str(base),placements=[],timeline='t',tracks=['A1'],peaks=[],seconds=1,note='',voices=[])))
''')
 (p/'Check.swift').write_text(Path('Audio.swift').read_text().split('struct Peaks: View')[0]
    .replace('Bundle.main.resourceURL', 'Optional(URL(fileURLWithPath:"/Applications/SPP Audio Studio.app/Contents/Resources"))')
    .replace('resources.appendingPathComponent("resolve/bridge.py")', 'Bundle.main.resourceURL!.appendingPathComponent("bridge.py")')+'''
@main struct Checks {
    @MainActor static func main() async {
        let m=ResolveModel()
        m.send("refresh")
        while !m.busy.isEmpty { try? await Task.sleep(for:.milliseconds(40)) }
        guard m.library != nil else { print(m.message);exit(1) }
        m.draft="今天是晴天。"
        let initial=m.library!.ref
        m.count=3
        m.generate()
        m.draft="第二句"
        var switched=false, starred=false
        for _ in 0..<500 {
            try? await Task.sleep(for:.milliseconds(200))
            m.checkLibrary()
            if m.library?.rows.count==1 && !switched && !m.generating.isEmpty {
                m.send("capture")
                switched=true
            }
            if switched && m.library?.ref != initial && !starred && !m.generating.isEmpty {
                m.send("star",name:m.library!.rows[0].name)
                starred=true
            }
            if m.generating.isEmpty && m.library?.rows.count==3 { break }
        }
        print("result",m.message,m.library!.rows.count,"star during generation",starred,m.library!.rows.contains{$0.star},"draft",m.draft)
        if let name=m.library?.rows.first?.name {print("peaks",TakeWave.read(m.library!.base+"/"+name).count)}
        guard switched, m.library!.ref != initial, m.library!.transcript.isEmpty, m.transcript.isEmpty,
              m.library!.rows.allSatisfy({ !($0.transcript ?? "").isEmpty }),
              m.library?.rows.count==3, starred, m.library!.rows.contains(where:{$0.star}),
              m.draft=="第二句", TakeWave.read(m.library!.base+"/"+m.library!.rows[0].name).count==96
        else { exit(1) }
        m.draft=""
    }
}''')
 subprocess.run(['xcrun','swiftc','-parse-as-library','../app/Diagnostics.swift',p/'Check.swift','-o',p/'check'],check=True)
 subprocess.run([p/'check'],check=True)
