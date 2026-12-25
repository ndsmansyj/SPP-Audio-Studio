"""Run only the requested local reference processing, in SPP's Python runtime."""
from pathlib import Path
import json
import os
import sys

resources = Path(os.environ.get('SPP_STUDIO_RESOURCES', '/Applications/SPP Audio Studio.app/Contents/Resources'))
sys.path.insert(0, str(resources / 'worker'))
import spp_worker as worker

mode, filename = sys.argv[1:]
path = Path(filename)
worker.ensure_dirs()
with worker.task_lock():
    if mode == 'vocals':
        # Do not add temporary separation files to Studio's user-facing history.
        worker.HISTORY_FILE = path.parent / 'separation.jsonl'
        args = worker.build_parser().parse_args(['separate', str(path), '--keep', 'vocals',
                                                '--format', 'WAV', '--output-dir', str(path.parent)])
        sys.exit(worker.cmd_separate(args))
    cfg = worker.resolve_environment()
    ffmpeg = worker.locate_ffmpeg()
    if not ffmpeg:
        raise RuntimeError('缺少 FFmpeg，请在「模型与环境」安装 Whisper 转写运行环境')
    os.environ.update(SPP_ASR_PY=str(cfg['asr_python']), SPP_ASR_MODEL=str(cfg['asr_model']),
                      SPP_ASR_SITE=str(cfg['asr_site']) if cfg['asr_python_source'] == 'managed' else '',
                      PATH=str(ffmpeg.parent) + ':/usr/bin:/bin:/usr/sbin:/sbin')
    import qwen_bridge
    print(json.dumps({'text': qwen_bridge.transcribe(path)}, ensure_ascii=False))
