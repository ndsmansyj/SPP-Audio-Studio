"""Exercise the panel's real SwiftUI sizing and grouping with isolated fixtures."""
from pathlib import Path
import subprocess
import tempfile

checks = r'''
@main struct PanelChecks {
    @MainActor static func main() {
        func take(_ group:String, _ number:Int, _ text:String) -> Take {
            Take(name:group+"_V0"+String(number)+".wav",text:text,seconds:3,
                 star:false,imported:false,voice:nil,job:nil,created:nil,transcript:nil)
        }
        // A short click seeks. A released drag must never trigger playback.
        let surface = TakeInput.Surface(frame:NSRect(x:0,y:0,width:200,height:25))
        var taps: [Double] = []
        surface.input = TakeInput(path:"/fixture.wav",begin:{ fatalError("unexpected drag") },
                                  seek:{ taps.append($0) })
        func mouse(_ type:NSEvent.EventType, _ x:CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with:type, location:NSPoint(x:x,y:12), modifierFlags:[],
                timestamp:0, windowNumber:0, context:nil, eventNumber:1, clickCount:1, pressure:1)!
        }
        surface.mouseDown(with:mouse(.leftMouseDown,99))
        surface.mouseDragged(with:mouse(.leftMouseDragged,100))
        surface.mouseUp(with:mouse(.leftMouseUp,100))
        surface.mouseUp(with:mouse(.leftMouseUp,150))
        precondition(taps == [0.5])
        let scripts = ScriptGroup.collect([take("aaaaaaaa",2,"同一句"),take("bbbbbbbb",1,"另一句"),
            take("cccccccc",1,"同一句"),take("aaaaaaaa",1,"同一句")])
        precondition(scripts.map(\.text) == ["同一句","另一句"])
        precondition(scripts[0].batches.map { $0[0].group } == ["aaaaaaaa","cccccccc"])
        precondition(scripts[0].batches[0].map(\.number) == [1,2])
        let script = scripts[0]
        precondition(script.selected(nil)[0].group == "aaaaaaaa")
        precondition(script.selected("cccccccc")[0].group == "cccccccc")
        precondition(script.selected("missing")[0].group == "aaaaaaaa")
        precondition(ScriptGroup.opening("第一句话。第二句话。") == "第一句话")
        precondition(ScriptGroup.opening("开头几句\n接下来是正文") == "开头几句")
        precondition(ScriptGroup.opening(String(repeating:"文",count:64)).count <= 27)
        let variants = ScriptGroup.collect([take("aaaaaaaa",1,"同一个开头。甲"),take("bbbbbbbb",1,"同一个开头。乙乙")])
        precondition(variants.count == 2 && variants.allSatisfy { $0.ambiguous })
        func height(_ text:String, _ width:CGFloat) -> CGFloat {
            let view = DraftEditor(text:.constant(text), limit:200).frame(width:width)
            return NSHostingView(rootView:view).fittingSize.height
        }
        let line = String(repeating:"旁白", count:60)
        let heights = [height("",500), height(line,500), height(line,360),
                       height("甲\n\n乙\n\n丙\n\n丁",500), height(String(repeating:line,count:10),360)]
        print("editor heights",heights)
        guard heights[0] < heights[1], heights[1] < heights[2], heights[3] > heights[0],
              heights[4] == 200 else { exit(1) }
    }
}
'''
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    swift = root / 'Check.swift'
    swift.write_text('import SwiftUI\n' + checks)
    subprocess.run(['xcrun','swiftc','-parse-as-library', '-D', 'STUDIO_TESTS', '-target', 'arm64-apple-macos14.0',
                    *Path('../app').glob('*.swift'), 'Audio.swift', swift,'-o',root/'check'], check=True)
    subprocess.run([root/'check'], check=True)
