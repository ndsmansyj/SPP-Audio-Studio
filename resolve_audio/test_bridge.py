import unittest
from unittest.mock import Mock, patch
import json
from pathlib import Path
import tempfile
import wave
import bridge


class Tests(unittest.TestCase):
    def test_older_resolve(self):
        with self.assertRaisesRegex(ValueError, '21.0.4'):
            bridge.selection(Mock(GetSelectedClips=None))
        self.assertEqual(bridge.timeline_marks(Mock(GetMarkInOut=None)), {})

    def test_utf8(self):
        text = 'a' * 79 + '声音与中文文案'
        self.assertEqual(bridge.run('/usr/bin/printf', '%s', text), text)
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / '素材.json'
            bridge.save(db, {'text':text})
            self.assertEqual(bridge.load(db, {}), {'text':text})

    def test_import_subset_twice(self):
        pool, root, dest, previous = Mock(), Mock(), Mock(), Mock()
        pool.GetRootFolder.return_value = root
        root.GetSubFolderList.return_value = []
        pool.GetCurrentFolder.return_value = previous
        dest.GetName.return_value = 'SPPAUDIO'
        dest.GetClipList.return_value = []
        def create(parent, name):
            self.assertIs(parent, root)
            self.assertEqual(name, 'SPPAUDIO')
            root.GetSubFolderList.return_value.append(dest)
        def select(folder):
            pool.GetCurrentFolder.return_value = folder
        def add(paths):
            self.assertIs(pool.GetCurrentFolder(), dest)
            for path in paths:
                clip = Mock()
                clip.GetClipProperty.return_value = path
                dest.GetClipList.return_value.append(clip)
        pool.AddSubFolder.side_effect = create
        pool.SetCurrentFolder.side_effect = select
        pool.ImportMedia.side_effect = add
        paths = ['/a.wav','/b.wav']
        for _ in range(2):
            self.assertEqual(bridge.media(pool,paths),set(paths))
            self.assertIs(pool.GetCurrentFolder(),previous)
        pool.ImportMedia.assert_called_once_with(paths)
        pool.ImportMedia.side_effect = None
        pool.ImportMedia.return_value = True
        self.assertNotIn('/c.wav', bridge.media(pool,['/c.wav']))

    def test_linked(self):
        t, a, v = Mock(), Mock(), Mock()
        t.GetSelectedClips.return_value = [v,a]
        v.GetTrackTypeAndIndex.return_value = ['video',1]
        a.GetTrackTypeAndIndex.return_value = ['audio',1]
        v.GetLinkedItems.return_value = [a]
        t.GetSetting.return_value = '25'
        a.GetMediaPoolItem.return_value.GetClipProperty.side_effect = {'File Path':__file__, 'FPS':'25'}.get
        a.GetSourceStartFrame.return_value = 50
        a.GetDuration.return_value = 100
        a.GetSourceStartTime.return_value = 3602
        a.GetSourceEndTime.return_value = 3606
        self.assertEqual(bridge.selection(t),[(__file__,2,4)])
        a.GetSourceEndTime.return_value = 3608
        with self.assertRaises(ValueError):
            bridge.selection(t)

    @unittest.skipUnless(bridge.RES.is_dir(), 'Requires SPP Audio Studio for Mac')
    def test_shared_templates(self):
        from unittest.mock import patch
        import os
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp):
            self.assertEqual(bridge.templates(), [])
            ref = Path(tmp) / '参考.wav'
            with wave.open(str(ref), 'wb') as audio:
                audio.setparams((1, 2, 24000, 0, 'NONE', 'none'))
                audio.writeframes(bytes(48000))
            name = '声音测试'
            text = '测试文案。'
            first = bridge.save_template(ref, name, text, {'temperature':0.75})
            second = bridge.save_template(ref, name, text, {})
            self.assertNotEqual(first,second)
            voices = bridge.templates()
            self.assertEqual(len(voices),2)
            db = Path(tmp) / '项目' / '_assets' / 'library.json'
            v = next(v for v in voices if v['id']==first)
            bridge.apply_template(v,db,{'rows':[]})
            state = bridge.load(db,{})
            self.assertEqual(state['transcript'], text)
            self.assertEqual(state['params']['temperature'],0.75)
            self.assertEqual(state['voice'],name)
            self.assertEqual(Path(state['ref']).parent,db.parent)
            self.assertTrue(Path(state['ref']).is_file())

    def test_concurrent_updates(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / 'lib.json'
            bridge.save(db,dict(rows=[dict(name='old',star=False)],ref='a',transcript=''))
            agent,ui,other = [bridge.load(db,{}) for _ in range(3)]
            bridge.commit_state(db,ui,star='old')
            other.update(ref='b',transcript='new text',voice='other',params={})
            bridge.commit_state(db,other)
            bridge.commit_state(db,agent,take=dict(name='new',transcript='old text'))
            latest=bridge.load(db,{})
            self.assertTrue(latest['rows'][1]['star'])
            self.assertEqual(latest['ref'],'b')
            self.assertEqual(latest['transcript'],'new text')
            self.assertEqual(len(latest['rows']),2)

    def test_old_batch_cannot_publish_transcript_after_recapture(self):
        # Replace the selection during synthesis, before the first or second commit.
        for switch_at in (1, 2):
            for new_ref in ('b.wav', 'a.wav'):
                with self.subTest(switch_at=switch_at, ref=new_ref), tempfile.TemporaryDirectory() as tmp:
                    base = Path(tmp)
                    db = base / '_assets/library.json'
                    a, b = (str(db.parent / x) for x in ('a.wav', new_ref))
                    state = dict(rows=[], ref=a, transcript='', params={}, voice='')
                    bridge.commit_state(db, state)
                    Path(a).touch()
                    Path(b).touch()
                    calls = []

                    def run(*args):
                        if args[0] == bridge.FF:
                            return ''
                        calls.append((str(args[2]), args[5]))
                        if len(calls) == switch_at:
                            bridge.commit_state(db, dict(rows=[], ref=b, transcript='', params={}, voice=''))
                        return json.dumps(dict(path='output', duration=3, ref_text='原话甲'))

                    with patch.object(bridge, 'HOME', base), patch.object(bridge, 'run', run):
                        bridge.generate(base, state, dict(text='文案', count=3, expectedRef=a))
                    latest = bridge.load(db, {})
                    self.assertEqual((latest['ref'], latest['transcript']), (b, ''))
                    self.assertEqual(calls, [(a, ''), (a, '原话甲'), (a, '原话甲')])
                    self.assertEqual([(r['ref'], r['transcript']) for r in latest['rows']], [(a, '原话甲')]*3)

    def test_append_retranscribes_legacy_cross_reference_text(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            db = base / '_assets/library.json'
            bad = dict(name='12345678_B_V01.wav', ref='b.wav', transcript='原话甲', text='B')
            old = dict(name='87654321_A_V01.wav', ref='a.wav', transcript='原话甲', text='A')
            state = dict(rows=[bad, old], ref='c.wav', transcript='原话丙')
            bridge.save(db, state)
            (db.parent / 'b.wav').touch()
            def run(*args):
                if args[0] != bridge.FF:
                    return json.dumps(dict(path='output', duration=3, ref_text=args[5] or '原话乙'))
            with patch.object(bridge, 'HOME', base), patch.object(bridge, 'run', run):
                bridge.generate(base, state, dict(name=bad['name']))
            latest = bridge.load(db, {})
            self.assertEqual(latest['rows'][0]['transcript'], '原话乙')
            self.assertEqual(latest['rows'][1:], [bad, old])
            self.assertEqual(latest['transcript'], '原话丙')

    def test_stale_request_for_same_file_and_generation_limit(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            db = base / '_assets/library.json'
            ref = db.parent / 'a.wav'
            state = dict(rows=[], ref=str(ref), transcript='', params={}, voice='')
            bridge.commit_state(db, state)
            ref.touch()
            req = dict(expectedRef=str(ref), refID='stale', text='短句', count=1)
            capped = json.dumps(dict(path='output', duration=96.0, ref_text='原话'))
            with patch.object(bridge, 'HOME', base), patch.object(bridge, 'run', return_value=capped):
                with self.assertRaisesRegex(ValueError, '参考音'):
                    bridge.generate(base, state, req)
                req['refID'] = state['refID']
                with self.assertRaisesRegex(ValueError, '上限'):
                    bridge.generate(base, state, req)
            self.assertEqual(bridge.load(db, {})['rows'], [])

    def test_dedup(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp)/'stage'/'ref.wav'
            src.parent.mkdir()
            src.write_bytes(b'test')
            first = bridge.store_ref(src)
            src.write_bytes(b'test')
            self.assertEqual(first,bridge.store_ref(src))
            src.write_bytes(b'other')
            self.assertNotEqual(first,bridge.store_ref(src))

    def test_reference_edit(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp)/'library.json'
            source = Path(tmp)/'source.wav'
            with wave.open(str(source),'wb') as f:
                f.setparams((1,2,24000,0,'NONE',''))
                f.writeframes(b''.join(bytes([n,0])*24000 for n in range(4)))
            original=source.read_bytes()
            state=dict(ref=str(source),transcript='original',rows=[],voice='',params={})
            bridge.save(db,state)
            def edit(a,b,vocals=False):
                bridge.edit_reference(db,state,dict(start=a,end=b,expectedRef=state['ref'],
                    editID=state.get('edit',{}).get('id',''),vocals=vocals))
            edit(1,3)
            with wave.open(state['ref']) as f:
                self.assertEqual(f.readframes(48000),bytes([1,0])*24000+bytes([2,0])*24000)
            first = state.copy()
            def stale(*args):
                edit(.5,3.5)
                return {'text':'wrong'}
            with patch.object(bridge,'reference_job',side_effect=stale):
                with self.assertRaises(ValueError):
                    bridge.transcribe_ref(db,first,dict(expectedRef=first['ref'],editID=first['edit']['id']))
            self.assertEqual(bridge.load(db,{})['transcript'],'')
            self.assertEqual(bridge.waveform(state['ref'])[0],3)
            before=bridge.load(db,{})
            with patch.object(bridge,'reference_job',side_effect=RuntimeError('test')):
                with self.assertRaises(RuntimeError):
                    edit(1,2,True)
            self.assertEqual(bridge.load(db,{}),before)
            with self.assertRaises(ValueError):
                edit(-1,2)
            edit(0,4)
            self.assertEqual(state['ref'],str(source))
            self.assertEqual(state['transcript'],'original')
            self.assertEqual(source.read_bytes(),original)

    def test_retimed_linked_current_and_selection(self):
        t, a, v = Mock(), Mock(), Mock()
        t.GetSetting.return_value = '59.94'
        t.GetStartFrame.return_value = 215784
        t.GetStartTimecode.return_value = '01:00:00;00'
        t.GetCurrentTimecode.return_value = '01:00:17;15'
        t.GetTrackCount.return_value = 1
        t.GetItemListInTrack.return_value = [a]
        t.GetSelectedClips.return_value = [v, a]
        v.GetTrackTypeAndIndex.return_value = ['video', 1]
        v.GetLinkedItems.return_value = [a]
        a.GetTrackTypeAndIndex.return_value = ['audio', 1]
        a.GetStart.return_value, a.GetEnd.return_value = 216637, 218424
        a.GetDuration.return_value = 1787
        a.GetMediaPoolItem.return_value.GetClipProperty.side_effect = {'File Path': __file__, 'FPS': '59.94'}.get
        a.GetSourceStartTime.return_value = 19932.425846666665
        a.GetSourceEndTime.return_value = 19965.25531
        a.GetSourceStartFrame.return_value = 197
        a.GetSourceEndFrame.return_value = 2162
        rate = bridge.fps('59.94')
        expected = [(__file__, 197 / rate, 1966 / rate)]
        self.assertEqual(bridge.at_playhead(t, 1), expected)
        self.assertEqual(bridge.selection(t), expected)
        t.GetMarkInOut.return_value = {'audio': {'in': 1000, 'out': 1100}}
        with self.assertRaisesRegex(ValueError, '变速'):
            bridge.marked(t, 1)
        for end in (None, 100, 197, 3000):
            a.GetSourceEndFrame.return_value = end
            with self.assertRaises(ValueError):
                bridge.selection(t)
        a.GetSourceEndFrame.return_value = 4196
        a.GetSourceEndTime.return_value = a.GetSourceStartTime.return_value + 4000 / rate
        with self.assertRaisesRegex(ValueError, '60'):
            bridge.at_playhead(t, 1)

    def test_current(self):
        t, a, b = Mock(), Mock(), Mock()
        t.GetSetting.return_value = '59.94'
        t.GetStartFrame.return_value = 215784
        t.GetStartTimecode.return_value = '01:00:00;00'
        t.GetCurrentTimecode.return_value = '01:01:00;04'
        self.assertEqual(bridge.tc_frames('01:00:00;00',59.94),215784)
        t.GetTrackCount.return_value = 2
        t.GetItemListInTrack.return_value = [a,b]
        a.GetStart.return_value,a.GetEnd.return_value = 215784,219384
        b.GetStart.return_value,b.GetEnd.return_value = 219384,219484
        from unittest.mock import patch
        with patch.object(bridge,'source',return_value=('b',0,1)) as src:
            self.assertEqual(bridge.at_playhead(t,2),[('b',0,1)])
            self.assertIs(src.call_args[0][0],b)
        transition = Mock()
        transition.GetStart.return_value = 219382
        transition.GetEnd.return_value = 219386
        transition.GetMediaPoolItem.return_value = None
        t.GetItemListInTrack.return_value = [a, transition, b]
        with patch.object(bridge, 'source', return_value=('b',0,1)):
            self.assertEqual(bridge.at_playhead(t,2), [('b',0,1)])
            transition.GetMediaPoolItem.return_value = Mock()
            with self.assertRaises(ValueError):
                bridge.at_playhead(t,2)
        t.GetItemListInTrack.return_value = [a,b]
        b.GetClipEnabled.return_value = False
        with self.assertRaises(ValueError):
            bridge.at_playhead(t,2)

    def test_drop_matches_resolved_file_only(self):
        t, clip, item, other = Mock(), Mock(), Mock(), Mock()
        t.GetTrackCount.return_value = 2
        t.GetItemListInTrack.side_effect = [[], [clip, other]]
        clip.GetMediaPoolItem.return_value = item
        clip.GetUniqueId.return_value = 'new'
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve() / 'SPP AUDIO'
            base.mkdir()
            alias = base.parent / 'link'
            alias.symlink_to(base)
            name = '口播_V01.wav'
            (base/name).touch()
            item.GetClipProperty.return_value = str(alias/name)
            other.GetMediaPoolItem.return_value.GetClipProperty.return_value = str(base.parent/name)
            self.assertEqual(bridge.placements(t,base,{name}), {'new':(name,item)})

    def test_drop(self):
        pool,root,folder,item = Mock(),Mock(),Mock(),Mock()
        pool.GetRootFolder.return_value = root
        root.GetSubFolderList.return_value = []
        folder.GetName.return_value = 'SPPAUDIO'
        folder.GetClipList.return_value = []
        item.GetUniqueId.return_value = 'x'
        pool.AddSubFolder.side_effect = lambda r,n: root.GetSubFolderList.return_value.append(folder)
        pool.MoveClips.side_effect = lambda clips,f: f.GetClipList.return_value.extend(clips)
        for _ in range(2):
            bridge.organize_drop(pool, {'x':item})
        pool.MoveClips.assert_called_once_with([item],folder)
        pool.AddSubFolder.assert_called_once_with(root,'SPPAUDIO')
        pool.ImportMedia.assert_not_called()
        pool.MoveClips.side_effect = None
        pool.MoveClips.return_value = True
        folder.GetClipList.return_value = []
        with self.assertRaises(RuntimeError):
            bridge.organize_drop(pool,{'x':item})

    def test_marks(self):
        t = Mock()
        t.GetStartFrame.return_value = 90000
        t.GetSetting.return_value = '25'
        t.GetTrackCount.return_value = 2
        t.GetIsTrackEnabled.return_value = True
        t.GetMarkInOut.return_value = {'audio':{'in':10,'out':59},'video':{'in':0,'out':49}}
        a,b = Mock(),Mock()
        a.GetStart.return_value, a.GetEnd.return_value = 90000, 90025
        b.GetStart.return_value, b.GetEnd.return_value = 90035, 90100
        t.GetItemListInTrack.return_value = [b,a]
        from unittest.mock import patch
        with patch.object(bridge,'source',side_effect=[('a',3,1),('b',4,2.6)]):
            self.assertEqual(bridge.marked(t,2),[('a',3.4,.6),(None,0,.4),('b',4,1)])
        t.GetItemListInTrack.assert_called_with('audio',2)
        t.GetMarkInOut.return_value['audio'] = {}
        with patch.object(bridge,'source',side_effect=[('a',3,1),('b',4,2.6)]):
            self.assertEqual(bridge.marked(t,2)[0], ('a',3,1))
        for marks in ({},{'in':1},{'out':10},{'in':30,'out':12},{'in':0,'out':1500}):
            t.GetMarkInOut.return_value = {'audio':marks}
            with self.assertRaises(ValueError):
                bridge.marked(t,2)

    def test_extract_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            src, out = Path(tmp)/'src.wav', Path(tmp)/'out.wav'
            with wave.open(str(src),'wb') as f:
                f.setparams((1,2,24000,0,'NONE',''))
                f.writeframes(b'\x00\x01'*24000 + b'\x00\x02'*24000)
            bridge.extract([(src,1,.5),(None,0,.1),(src,0,.5)],out)
            with wave.open(str(out),'rb') as f:
                self.assertEqual(f.readframes(26400),b'\x00\x02'*12000+bytes(4800)+b'\x00\x01'*12000)


if __name__ == '__main__':
    unittest.main()
