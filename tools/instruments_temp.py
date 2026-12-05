"""Clean Mac-side Instruments scratch recordings after xctrace exits."""
from pathlib import Path
import subprocess


def recorders_running():
    return subprocess.run(['pgrep', '-x', 'xctrace'], capture_output=True).returncode == 0


def remove_recording_temps(temp_dir, since, busy=recorders_running, existing=()):
    if busy():
        return {'skipped': 'another xctrace is running'}
    removed = []
    for path in sorted(Path(temp_dir).glob('instruments*.ktrace')):
        if path in existing:
            continue
        try:
            stat = path.stat()
            if stat.st_mtime < since:
                continue
            path.unlink()
        except OSError:
            continue
        removed.append({'name': path.name, 'bytes': stat.st_size})
    return {'removed': removed, 'bytes': sum(row['bytes'] for row in removed)}
