"""Open the Resolve view in the installed Studio, including when already running."""
from pathlib import Path
import subprocess

link = Path.home() / 'Library/Application Support/SPP Resolve Audio/studio-path.txt'
studio = Path(link.read_text(encoding='utf-8')) if link.is_file() else None
if not studio or not (studio / 'Contents/MacOS/SPPAudioStudio').is_file():
    studio = Path('/Applications/SPP Audio Studio.app')
subprocess.run(['/usr/bin/open', '-a', str(studio), 'spp-audio-studio://resolve'], check=True)
