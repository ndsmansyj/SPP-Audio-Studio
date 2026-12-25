"""Use the installed SPP engine without adding scratch files to its history."""
import sys
import os
import json
from pathlib import Path

resources = Path(os.environ.get('SPP_STUDIO_RESOURCES', '/Applications/SPP Audio Studio.app/Contents/Resources'))
sys.path.insert(0, str(resources / 'worker'))
import spp_worker

ref, out, text, transcript = sys.argv[1:5]
params = json.loads(sys.argv[5]) if len(sys.argv) > 5 else {}
spp_worker.ensure_dirs()
with spp_worker.task_lock():
    result = spp_worker.bridge_clone(Path(ref), text, transcript, Path(out), float(params.get('temperature', 0.9)),
                                 float(params.get('top_p', 1)), int(params.get('top_k', 50)),
                                 float(params.get('repetition_penalty', 1.05)))
print(json.dumps(result, ensure_ascii=False))
