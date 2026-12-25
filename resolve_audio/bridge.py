"""One JSON request per invocation. No timeline writes."""
import json
import fcntl
import hashlib
import time
from contextlib import contextmanager
from array import array
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid
import wave

RES = Path(os.environ.get('SPP_STUDIO_RESOURCES', '/Applications/SPP Audio Studio.app/Contents/Resources'))
FF = next((str(p) for p in [Path('/opt/homebrew/bin/ffmpeg'), Path('/usr/local/bin/ffmpeg'),
          *(Path.home() / 'Library/Application Support/SPP Audio Studio/Runtime' / name / 'ffmpeg/ffmpeg'
            for name in ('mel', 'asr'))] if os.access(p, os.X_OK)), 'ffmpeg')
HOME = Path.home() / 'Library/Application Support/SPP Resolve Audio'


def run(*args):
    if args[0] == 'ffmpeg':
        import shutil
        if not shutil.which('ffmpeg'):
            raise RuntimeError('缺少 FFmpeg，请在「模型与环境」安装 Whisper 转写或人声分离运行环境')
    proc = subprocess.run(list(map(str, args)), capture_output=True, encoding='utf-8',
                          env={**os.environ, 'PYTHONDONTWRITEBYTECODE': '1', 'PYTHONUTF8': '1', 'PYTHONIOENCODING': 'utf-8',
                               'LC_ALL': 'en_US.UTF-8', 'LANG': 'en_US.UTF-8'})
    if proc.returncode:
        raise RuntimeError((proc.stderr or proc.stdout)[-1200:] or f'退出码 {proc.returncode}')
    return proc.stdout


def save(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w', encoding='utf-8') as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(f.name, path)


def load(path, default):
    return json.loads(path.read_text(encoding='utf-8')) if path.is_file() else default


def fps(value):
    rate = float(str(value).split()[0])
    for n in (24, 30, 48, 60, 120):
        if abs(rate - n / 1.001) < .005:
            return n / 1.001
    return rate


def infer(t):
    roots = set()
    for i in range(1, t.GetTrackCount('video') + 1):
        for c in t.GetItemListInTrack('video', i) or []:
            m = c.GetMediaPoolItem()
            path = Path(m.GetClipProperty('File Path') or '') if m else None
            if path and path.parts[:2] == ('/', 'Volumes') and len(path.parts) >= 5:
                roots.add(Path(*path.parts[:4]))
            elif path and path.is_absolute():
                return None
    return next(iter(roots)) if len(roots) == 1 else None


def source(c, rate, *, whole=False):
    m = c.GetMediaPoolItem()
    if not m or not Path(m.GetClipProperty('File Path') or '').is_file():
        raise ValueError('请选择有本地源文件的普通音视频片段')
    duration = c.GetDuration(True) / rate
    source_rate = fps(m.GetClipProperty('FPS') or rate)
    first = c.GetSourceStartFrame()
    elapsed = c.GetSourceEndTime() - c.GetSourceStartTime()
    if elapsed <= 0 or not isinstance(first, (int, float)) or first < 0:
        raise ValueError('无法定位正向源音频，请选择普通片段')
    start = first / source_rate
    if abs(elapsed - duration) > max(.09, 2/rate):
        if not whole:
            raise ValueError('I/O 范围包含变速片段，请用「当前单片段」或「选中片段」取原声，再拖选波形')
        # Whole clips need only the source bounds. Resolve reports an inclusive
        # source out frame, while linked audio times can include subframe handles.
        read_end = getattr(c, 'GetSourceEndFrame', None)
        last = read_end() if callable(read_end) else None
        if not isinstance(last, (int, float)) or last <= first:
            raise ValueError('无法确认变速片段的源入出点，请选择正向片段')
        duration = (last - first + 1) / source_rate
        if abs(duration - elapsed) > max(.09, 2/source_rate):
            raise ValueError('变速片段的源帧范围与时长不一致，无法安全取音')
    return m.GetClipProperty('File Path'), start, duration


def timeline_marks(t):
    read = getattr(t, 'GetMarkInOut', None)
    return (read() or {}) if callable(read) else {}


def marked(t, track):
    marks = timeline_marks(t)
    pair = marks.get('audio') or marks.get('video') or {}
    if not all(isinstance(pair.get(k), int) and pair[k] >= 0 for k in ('in', 'out')):
        raise ValueError('请先在时间线上按 I 和 O 标出完整范围')
    rate = fps(t.GetSetting('timelineFrameRate'))
    # Resolve marks are relative to the start, with an inclusive out frame.
    first = t.GetStartFrame() + pair['in']
    end = t.GetStartFrame() + pair['out'] + 1
    if not 0 < end - first <= rate * 60 + .5:
        raise ValueError('入出点范围应在 60 秒以内，建议 5–15 秒')
    if not 1 <= track <= t.GetTrackCount('audio') or not t.GetIsTrackEnabled('audio', track):
        raise ValueError(f'A{track} 不可用，请切换音轨')
    parts = []
    cursor = first
    for c in sorted(t.GetItemListInTrack('audio', track) or [], key=lambda c: c.GetStart(True)):
        pos = c.GetStart(True)
        left, right = max(first, pos), min(end, c.GetEnd(True))
        if right <= left or not c.GetClipEnabled():
            continue
        if left < cursor - .01:
            raise ValueError('范围内有重叠片段，请缩小范围或更换音轨')
        path, offset, _ = source(c, rate)
        if left > cursor:
            parts.append((None, 0, (left - cursor) / rate))
        parts.append((path, offset + (left - pos) / rate, (right - left) / rate))
        cursor = right
    if not parts:
        raise ValueError(f'A{track} 在入出点之间没有可用声音')
    if cursor < end:
        parts.append((None, 0, (end - cursor) / rate))
    return parts


def tc_frames(tc, rate):
    h, m, s, f = map(int, re.split(r'[:;.]', tc))
    minutes = h * 60 + m
    nominal = round(rate)
    frames = (minutes * 60 + s) * nominal + f
    if ';' in tc:
        frames -= round(nominal / 15) * (minutes - minutes // 10)
    return frames


def at_playhead(t, track):
    rate = fps(t.GetSetting('timelineFrameRate'))
    if not 1 <= track <= t.GetTrackCount('audio') or not t.GetIsTrackEnabled('audio', track):
        raise ValueError(f'A{track} 不可用，请切换音轨')
    start = t.GetStartTimecode()
    offset = tc_frames(t.GetCurrentTimecode(), rate) - tc_frames(start, rate)
    if offset < 0:
        offset += tc_frames('24:00:00;00' if ';' in start else '24:00:00:00', rate)
    pos = t.GetStartFrame() + offset
    clips = [c for c in t.GetItemListInTrack('audio', track) or []
             if c.GetStart() <= pos < c.GetEnd() and c.GetClipEnabled()]
    # Resolve also returns crossfades as track items spanning the cut.
    if len(clips) > 1:
        clips = [c for c in clips if c.GetMediaPoolItem()]
    if len(clips) != 1:
        raise ValueError(f'A{track} 播放头下没有唯一可用片段，请移动播放头或直接选中片段')
    part = source(clips[0], rate, whole=True)
    if part[2] > 60.01:
        raise ValueError('原速参考音超过 60 秒，请选更短片段')
    return [part]


def selection(t):
    if not callable(getattr(t, 'GetSelectedClips', None)):
        raise ValueError('选中片段需要达芬奇 21.0.4 或更高版本，请改用「当前单片段」')
    selected = t.GetSelectedClips() or []
    items = {}
    for c in selected:
        kind = c.GetTrackTypeAndIndex()[0]
        if kind not in ('audio', 'video'):
            continue
        linked = [x for x in c.GetLinkedItems() or [] if x.GetTrackTypeAndIndex()[0] == 'audio'] if kind == 'video' else []
        for x in linked or [c]:
            items[x.GetUniqueId()] = x
    rate = fps(t.GetSetting('timelineFrameRate'))
    clips = []
    for c in sorted(items.values(), key=lambda x: x.GetStart(True)):
        clips.append(source(c, rate, whole=True))
    if sum(x[2] for x in clips) > 60.01:
        raise ValueError('参考音请控制在 60 秒内，建议选 5–15 秒清晰单人讲话')
    return clips


def extract(clips, target):
    with tempfile.TemporaryDirectory() as tmp:
        with wave.open(str(target), 'wb') as out:
            out.setparams((1, 2, 24000, 0, 'NONE', ''))
            for i, (path, start, duration) in enumerate(clips):
                if not path:
                    out.writeframes(bytes(2 * round(duration * 24000)))
                    continue
                part = Path(tmp) / f'{i}.wav'
                run(FF, '-v', 'error', '-nostdin', '-ss', start, '-i', path, '-t', duration,
                    '-map', '0:a:0', '-ac', 1, '-ar', 24000, '-c:a', 'pcm_s16le', part)
                with wave.open(str(part), 'rb') as src:
                    if not src.getnframes() or abs(src.getnframes()/24000 - duration) > .1:
                        raise ValueError('参考音长度异常，请重新选择')
                    out.writeframes(src.readframes(src.getnframes()))


def pool_files(folder):
    return {os.path.realpath(c.GetClipProperty('File Path')) for c in folder.GetClipList() or []
            if c.GetClipProperty('File Path')} if folder else set()


def placements(t, base, names):
    # Correlate a drag with Resolve's own timeline readback, including the pool ID.
    wanted = {str(base / name): name for name in names}
    found = {}
    if wanted:
        for index in range(1, t.GetTrackCount('audio') + 1):
            for clip in t.GetItemListInTrack('audio', index) or []:
                item = clip.GetMediaPoolItem()
                path = item.GetClipProperty('File Path') if item else None
                name = wanted.get(path)
                if not name and path and os.path.basename(path) in names:
                    name = wanted.get(os.path.realpath(path))
                if name:
                    found[clip.GetUniqueId()] = (name, item)
    return found


def audio_folder(pool, create):
    root = pool.GetRootFolder()
    def find():
        return next((f for f in root.GetSubFolderList() or [] if f.GetName() == 'SPPAUDIO'), None)
    folder = find()
    if not folder and create:
        pool.AddSubFolder(root, 'SPPAUDIO')
        folder = find()
        if not folder:
            raise RuntimeError('无法创建达芬奇媒体夹 Master / SPPAUDIO')
    return folder


def organize_drop(pool, items):
    folder = audio_folder(pool, create=True)
    def ids():
        return {c.GetUniqueId() for c in folder.GetClipList() or []}
    existing = ids()
    pending = [item for key, item in items.items() if key not in existing]
    if pending:
        pool.MoveClips(pending, folder)
    if not set(items).issubset(ids()):
        raise RuntimeError('已拖入时间线，但未能归入 SPPAUDIO，请用「导入达芬奇」重试')


def media(pool, paths):
    folder = audio_folder(pool, create=bool(paths))
    if paths:
        previous = pool.GetCurrentFolder()
        try:
            missing = sorted(set(paths) - pool_files(folder))
            if missing:
                pool.SetCurrentFolder(folder)
                if pool.GetCurrentFolder().GetUniqueId() != folder.GetUniqueId():
                    raise RuntimeError('媒体夹定位失败')
                pool.ImportMedia(missing)
        finally:
            if previous:
                pool.SetCurrentFolder(previous)
    return pool_files(folder)


def studio(*args):
    data = json.loads(run(RES/'runtime/python/bin/python3.11', RES/'worker/spp_worker.py', *args).splitlines()[-1])
    if not data.get('ok'):
        raise ValueError(data.get('error', '工作台模板读取失败'))
    return data


def templates():
    voices = []
    for cfg in studio('voice-list')['templates']:
        folder = Path(cfg['folder'])
        audio = folder / cfg['reference_audio']
        if audio.resolve().parent != folder.resolve() or not audio.is_file():
            continue
        voices.append(dict(id=cfg['id'], name=cfg['name'], path=str(audio),
                           text=cfg.get('reference_text') or '', note=cfg.get('note') or '',
                           preferred=bool(cfg.get('default')), params=cfg.get('params') or {}))
    return voices


def save_template(path, name, text, params):
    if not name.strip() or not path.is_file():
        raise ValueError('请填写模板名称并确认参考音可用')
    extra = []
    for key in ('temperature', 'top_p', 'top_k', 'repetition_penalty'):
        if key in params:
            extra.extend(['--' + key.replace('_', '-'), str(params[key])])
    result = studio('voice-save', '--name=' + name.strip(), '--ref-audio', path,
                    '--ref-text=' + text.strip(), *extra)
    return result['template']['id']


@contextmanager
def exclusive(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def store_ref(staged):
    # Key new reference files by content. Leave legacy UUIDs and history untouched.
    path = staged.parent.parent / (hashlib.sha256(staged.read_bytes()).hexdigest() + '.wav')
    if not path.exists():
        staged.rename(path)
    elif path.is_symlink() or path.read_bytes() != staged.read_bytes():
        raise ValueError('参考音缓存异常，请检查项目目录')
    return path


def matches_selection(state, request):
    return (request.get('expectedRef', state['ref']) == state['ref'] and
            request.get('refID', state.get('refID', '')) == state.get('refID', ''))


def legacy_conflict(origin, rows):
    # Old batches could inherit the preceding selection's transcript. Never
    # change their stored metadata. Request fresh ASR when reusing that pair.
    if origin.get('refID') or origin.get('voice') or not origin.get('transcript'):
        return False
    for row in reversed(rows):
        if row.get('name') == origin.get('name'):
            break
        if (row.get('transcript') == origin['transcript'] and
                Path(row['ref']).name != Path(origin['ref']).name):
            return True
    return False


def commit_state(db, snapshot, *, star=None, take=None, publish_from=None):
    # Only merge the fields owned by this operation, under a short per-project lock.
    with exclusive(db.with_suffix('.lock')):
        latest = load(db, snapshot.copy())
        if star:
            row = next(x for x in latest['rows'] if x['name'] == star)
            row['star'] = not row['star']
        elif take:
            latest['rows'].insert(0, take)
            # Snapshot is refreshed after every take. Only the first take may
            # publish, and only against the selection pinned at submission.
            if (publish_from and latest.get('ref') == take['ref'] and
                    all(latest.get(k) == publish_from.get(k) for k in ('refID', 'edit', 'transcript'))):
                latest['transcript'] = take['transcript']
                latest['refID'] = take['refID']
        else:
            latest.pop('edit', None)
            latest['refID'] = uuid.uuid4().hex
            for key in ('ref', 'transcript', 'voice', 'params'):
                latest[key] = snapshot[key]
        save(db, latest)
        snapshot.clear()
        snapshot.update(latest)


def apply_template(voice, db, state):
    db.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=db.parent) as tmp:
        staged = Path(tmp) / 'voice.wav'
        run(FF, '-v', 'error', '-nostdin', '-i', voice['path'], '-map', '0:a:0',
            '-ac', 1, '-ar', 24000, '-c:a', 'pcm_s16le', staged)
        ref = store_ref(staged)
    state.update(ref=str(ref), transcript=voice['text'], voice=voice['name'], params=voice['params'])
    commit_state(db, state)


def reference_job(mode, path):
    result = run(RES/'runtime/python/bin/python3.11', Path(__file__).with_name('reference.py'), mode, path)
    return json.loads(result.splitlines()[-1])


def original_ref(db, state):
    name = (state.get('edit') or {}).get('source') or state['ref']
    source = db.parent / Path(name).name
    if source.is_symlink() or not source.is_file():
        raise ValueError('找不到原始参考音，请重新取音')
    return source


def edit_reference(db, state, req):
    # Source offsets are always absolute, including after multiple edits.
    source = original_ref(db, state)
    previous = state.get('edit') or {}
    if not matches_selection(state, req) or req['editID'] != previous.get('id', ''):
        raise ValueError('参考音已更新，请刷新')
    vocals = bool(req.get('vocals'))
    with wave.open(str(source), 'rb') as wav:
        rate, frames = wav.getframerate(), wav.getnframes()
        left = round(req['start'] * rate)
        right = round(req['end'] * rate)
        if not 0 <= left < right <= frames:
            raise ValueError('裁切范围超出原始参考音')
        full = left == 0 and right == frames
        if not full and right - left < rate * 0.25:
            raise ValueError('请至少选择 0.25 秒')
        wav.setpos(left)
        with tempfile.TemporaryDirectory(dir=db.parent) as tmp:
            staged = Path(tmp) / 'cut.wav'
            with wave.open(str(staged), 'wb') as out:
                out.setparams(wav.getparams())
                out.writeframes(wav.readframes(right-left))
            if vocals:
                stem = reference_job('vocals', staged)['vocals']
                staged = Path(tmp) / 'clean.wav'
                extract([(stem, 0, (right-left)/rate)], staged)
            ref = source if full and not vocals else store_ref(staged)

    old_text = previous.get('originalText', req.get('transcript', state['transcript']))
    with exclusive(db.with_suffix('.lock')):
        latest = load(db, {})
        if (latest.get('refID') != state.get('refID') or latest.get('edit') != state.get('edit') or
                Path(latest.get('ref', '')).name != Path(state['ref']).name):
            raise ValueError('已更换参考音，本次处理未应用')
        latest.update(ref=str(ref), refID=uuid.uuid4().hex, transcript=old_text if full and not vocals else '',
                      edit=dict(id=uuid.uuid4().hex, source=source.name, start=left/rate, end=right/rate,
                                vocals=vocals, originalText=old_text))
        save(db, latest)
        state.update(latest)


def transcribe_ref(db, state, req):
    def matches(data):
        return (data.get('refID') == state.get('refID') and matches_selection(data, req) and
                (data.get('edit') or {}).get('id', '') == req['editID'])
    if not matches(state):
        raise ValueError('选区已更改，本次转写未应用')
    path = Path(state['ref'])
    if not path.is_file() or path.is_symlink():
        raise ValueError('参考音不可用')
    text = reference_job('transcribe', path)['text']
    with exclusive(db.with_suffix('.lock')):
        latest = load(db, {})
        if not matches(latest) or latest['transcript'] != state['transcript']:
            raise ValueError('选区或原话已更改，本次转写未应用')
        latest['transcript'] = text
        save(db, latest)
        state.update(latest)


def waveform(path):
    with wave.open(str(path), 'rb') as wav:
        duration = wav.getnframes() / wav.getframerate()
        samples = array('h', wav.readframes(wav.getnframes()))
        n = min(240, len(samples))
        values = [max(map(abs, samples[i*len(samples)//n:(i+1)*len(samples)//n])) for i in range(n)]
    return duration, values


def generate(base, state, req):
    db = base / '_assets/library.json'
    repeat = bool(req.get('name'))
    origin = next(x for x in state['rows'] if x['name'] == req['name']) if repeat else state.copy()
    if not repeat and not matches_selection(state, req):
        raise ValueError('参考音已改变，请刷新并确认音色')
    ref = db.parent / Path(origin['ref']).name
    text = (origin['text'] if repeat else req['text']).strip()
    if not text or not ref.is_file() or ref.is_symlink():
        raise ValueError('需要有效的参考音和文案')
    group = origin['name'].split('_')[0] if repeat else uuid.uuid4().hex[:8]
    prefix = re.sub(r'[^\w]', '', text)[:16] or '口播'
    transcript = (origin['transcript'] if repeat else req.get('transcript', origin['transcript'])).strip()
    if transcript == origin.get('transcript') and legacy_conflict(origin, state['rows']):
        transcript = ''
    ref_id = origin.get('refID') or uuid.uuid4().hex
    params = origin.get('params', {})
    total = 1 if repeat else min(5, max(1, int(req['count'])))
    with exclusive(HOME/'queue.lock'):
        rows = load(db, state)['rows']
        sequence = [int(x['name'].rsplit('_V',1)[1][:-4]) for x in rows if x['name'].startswith(group + '_')]
        if sequence and not repeat:
            raise ValueError('批次编号冲突，请重试')
        for index in range(total):
            version = max(sequence, default=0) + index + 1
            with tempfile.TemporaryDirectory() as tmp:
                result = json.loads(run(RES/'runtime/python/bin/python3.11', Path(__file__).with_name('synth.py'),
                                        ref, tmp, text, transcript, json.dumps(params)).splitlines()[-1])
                # Installed MLX Qwen defaults to 1200 frames at 12.5 Hz.
                # A take hitting the exact ceiling may be looping or cut off.
                if result['duration'] == 1200 / 12.5:
                    raise ValueError(f'第 {index+1} 段达到 96 秒上限，未保存该段。请核对参考音原话或分段生成')
                transcript = result.get('ref_text') or transcript
                name = f'{group}_{prefix}_V{version:02}.wav'
                dest = base / name
                run(FF, '-nostdin', '-v', 'error', '-n', '-i', result['path'], '-ar', 48000, '-c:a', 'pcm_s24le', dest)
                take = dict(name=name, text=text, seconds=result['duration'], star=False, ref=str(ref),
                            refID=ref_id, transcript=transcript, voice=origin.get('voice', ''), params=params,
                            job=req.get('job',''), created=time.time())
                commit_state(db, state, take=take, publish_from=origin if not repeat and index == 0 else None)


def handle(req):
    sys.path.insert(0, '/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/Modules')
    try:
        import DaVinciResolveScript
        r = DaVinciResolveScript.scriptapp('Resolve')
    except (ImportError, OSError) as exc:
        raise RuntimeError('无法载入达芬奇脚本接口，请检查 Resolve 安装 · ' + str(exc)) from exc
    if not r:
        raise RuntimeError('请打开 DaVinci Resolve Studio，在「偏好设置 → 系统 → 常规」将外部脚本设为「本地」，再点「刷新项目」')
    p = r and r.GetProjectManager().GetCurrentProject()
    t = p and p.GetCurrentTimeline()
    if not t:
        raise RuntimeError('请打开达芬奇时间线，并启用本地外部脚本')
    uid = p.GetUniqueId()
    action = req['action']
    if action != 'refresh' and uid != req.get('uid') and not (action == 'folder' and not req.get('uid')):
        raise ValueError('工程已切换，请刷新')
    if action in ('io', 'capture', 'current', 'generate') and req.get('timeline') and req['timeline'] != t.GetUniqueId():
        raise ValueError('时间线已切换，请刷新后重试')
    config = HOME / (uid + '.json')
    root = req.get('folder') or load(config, None) or infer(t)
    if not root or not Path(root).is_dir():
        raise ValueError('请用右上角文件夹按钮指定已挂载的工程根目录')
    root = Path(root).resolve()
    base = root / 'SPP AUDIO'
    if action not in ('refresh', 'folder') and str(base) != req['base']:
        raise ValueError('素材目录发生变化，请刷新')
    if action == 'folder' and root.name.casefold() == 'spp audio':
        root = root.parent
        base = root / 'SPP AUDIO'
    if base.is_symlink() or (base/'_assets').is_symlink():
        raise ValueError('请使用真实目录')
    db = base/'_assets/library.json'
    state = load(db, dict(rows=[], ref='', transcript=''))
    if action == 'folder':
        save(config, str(root))
    if state.get('ref'):
        state['ref'] = str(db.parent / Path(state['ref']).name)
    rows = state['rows']
    paths = []
    note = ''
    for row in rows:
        path = base/row['name']
        if path.parent != base or path.is_symlink() or path.suffix != '.wav':
            raise ValueError('素材索引中有无效路径')
    voices = templates()
    if action == 'trim':
        edit_reference(db, state, req)
        note = '已更新参考音'
    elif action == 'asr':
        transcribe_ref(db, state, req)
        note = '已转写选中范围'
    elif action == 'useVoice':
        voice = next((v for v in voices if v['id'] == req['name']), None)
        if not voice:
            raise ValueError('模板已变化，请刷新声音模板')
        apply_template(voice, db, state)
        note = '已使用声音模板 · ' + voice['name']
    elif action == 'saveVoice':
        if req['name']:
            take = next(row for row in rows if row['name'] == req['name'])
            path, text, params = base/take['name'], take['text'], {}
        else:
            if not matches_selection(state, req):
                raise ValueError('参考音已改变，请刷新后再保存')
            path, text, params = Path(state['ref']), req['transcript'], state.get('params', {})
        saved = save_template(path, req['title'], text, params)
        voices = templates()
        if not any(v['id'] == saved for v in voices):
            raise ValueError('工作台未能回读新模板，请先刷新')
        note = '已保存到 SPP 工作台 · ' + req['title']
    elif action in ('capture', 'io', 'current'):
        track = int(req.get('track', 1))
        if action == 'current':
            clips = at_playhead(t, track)
        elif action == 'io':
            clips = marked(t, track)
        else:
            clips = selection(t)
        if not clips:
            raise ValueError('请在时间线上选中一个或多个说话片段，再点「选中片段」')
        db.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=db.parent) as tmp:
            staged = Path(tmp) / 'ref.wav'
            extract(clips, staged)
            ref = store_ref(staged)
        state.update(ref=str(ref), transcript='', voice='', params={})
        commit_state(db, state)
        count = sum(bool(x[0]) for x in clips)
        note = {'current': f'已提取 A{track} 播放头下的片段 · 源文件原速', 'io': f'已提取 A{track} 入点到出点的声音',
                'capture': f'已提取选中的 {count} 段声音 · 源文件原速'}[action]
    elif action == 'generate':
        generate(base, state, req)
        note = '生成完成'
    elif action == 'reuse':
        row = next(x for x in rows if x['name'] == req['name'])
        ref = db.parent / Path(row['ref']).name
        if not ref.is_file():
            raise ValueError('参考音丢失')
        state.update(ref=str(ref), transcript='' if legacy_conflict(row, rows) else row['transcript'],
                     voice=row.get('voice',''), params=row.get('params',{}))
        commit_state(db, state)
    elif action == 'star':
        commit_state(db, state, star=req['name'])
    elif action == 'import':
        paths = [str(base/x['name']) for x in rows if x['name'] in req['names']]
        if not paths or not all(Path(x).is_file() for x in paths):
            raise ValueError('请检查勾选的音频文件是否存在')
    rows = state['rows']
    current = r.GetProjectManager().GetCurrentProject()
    if not current or current.GetUniqueId() != uid:
        raise ValueError('工程已切换，请刷新当前工程')
    timeline = t.GetUniqueId()
    names = {row['name'] for row in rows}
    placed = placements(t, base, names)
    if action == 'drop':
        if timeline != req['timeline'] or req['name'] not in names:
            raise ValueError('时间线或素材已切换，未自动归入媒体夹')
        new = {item.GetUniqueId(): item for key, (name, item) in placed.items()
               if name == req['name'] and key not in req['before']}
        for delay in (0.25, 0.55, 1.0):
            if new:
                break
            time.sleep(delay)
            active = r.GetProjectManager().GetCurrentProject()
            if not active or active.GetUniqueId() != uid or active.GetCurrentTimeline().GetUniqueId() != timeline:
                raise ValueError('工程或时间线已切换，已停止归档')
            placed = placements(t, base, names)
            new = {item.GetUniqueId(): item for key, (name, item) in placed.items()
                   if name == req['name'] and key not in req['before']}
        if new:
            organize_drop(current.GetMediaPool(), new)
            note = '已归入达芬奇媒体夹 Master / SPPAUDIO'
    existing = media(current.GetMediaPool(), paths)
    if paths:
        missing = len(set(paths) - existing)
        note = f'达芬奇媒体夹 SPPAUDIO 已有 {len(paths)-missing} 段所选音频' + (f'，{missing} 段未导入' if missing else '')
    for x in rows:
        x['imported'] = str(base/x['name']) in existing
    tracks = [f'A{i}  {t.GetTrackName("audio", i) or ""}'.strip()
              for i in range(1, t.GetTrackCount('audio') + 1)]
    peaks = []
    seconds = originalSeconds = 0
    if state['ref'] and Path(state['ref']).is_file():
        try:
            originalSeconds, peaks = waveform(original_ref(db, state))
        except ValueError:
            originalSeconds, peaks = waveform(state['ref'])
            state.pop('edit', None)
        with wave.open(state['ref'], 'rb') as wav:
            seconds = wav.getnframes() / wav.getframerate()
    marks = timeline_marks(t)
    pair = marks.get('audio') or marks.get('video') or {}
    target = None
    if 0 <= pair.get('in', -1) <= pair.get('out', -1):
        target = (pair['out'] - pair['in'] + 1) / fps(t.GetSetting('timelineFrameRate'))
    if legacy_conflict(state, rows):
        state['transcript'] = ''
    return dict(**state, originalSeconds=originalSeconds, target=target, voices=voices, timeline=timeline, placements=list(placed), peaks=peaks, tracks=tracks, seconds=seconds, uid=uid, project=p.GetName(), base=str(base), note=note)


if __name__ == '__main__':
    try:
        sys.stderr.reconfigure(encoding='utf-8')
        request = json.loads(sys.stdin.buffer.read().decode('utf-8'))
        sys.stdout.buffer.write(json.dumps(handle(request), ensure_ascii=False).encode('utf-8'))
    except Exception as e:
        print(str(e), file=sys.stderr)
        sys.exit(1)
