"""Read weighted Time Profiler samples. xctrace stores frames leaf first and interns XML nodes."""
from functools import lru_cache
from typing import NamedTuple
import xml.etree.ElementTree as ET


class Sample(NamedTuple):
    time_ns: int
    pid: int
    main: bool
    weight_ns: int
    stack: tuple


def samples(path, pid=None):
    root = ET.parse(path).getroot()
    if len(root.findall('.//node')) > 1:
        raise ValueError('Export the Time Profiler table from exactly one run')
    refs = {}
    for node in root.iter():
        key = node.get('id')
        if key:
            if key in refs:
                raise ValueError(f'Duplicate Time Profiler XML ID {key}')
            refs[key] = node

    def resolve(node):
        if node is None:
            raise ValueError('Missing required Time Profiler column or child')
        key = node.get('ref')
        if key and (key not in refs or refs[key].tag != node.tag):
            raise ValueError(f'Invalid {node.tag} reference {key}')
        return refs[key] if key else node

    @lru_cache(maxsize=None)
    def frame_name(frame):
        image = frame.find('binary')
        module = resolve(image).get('name') if image is not None else None
        name = frame.get('name') or frame.get('fmt') or ''
        if not name or name == frame.get('addr') or name.startswith('0x'):
            name = '[unresolved]'
        return f'{module}!{name}' if module else name

    @lru_cache(maxsize=None)
    def root_first(backtrace):
        frames = tuple(frame_name(resolve(frame)) for frame in backtrace.iter('frame'))
        if not frames:
            raise ValueError('A sampled backtrace has no frames')
        return frames[::-1]

    for row in root.iter('row'):
        process = resolve(row.find('process'))
        owner = int(resolve(process.find('pid')).text)
        if pid is not None and owner != pid:
            continue
        thread = resolve(row.find('thread')).get('fmt', '')
        timestamp = int(resolve(row.find('sample-time')).text)
        weight = int(resolve(row.find('weight')).text)
        if timestamp < 0 or weight <= 0:
            raise ValueError('Invalid sample timestamp or weight')
        stack = row.find('tagged-backtrace')
        if stack is None:
            stack = row.find('backtrace')
        if stack is None and len(row) and row[-1].tag == 'sentinel':
            frames = ('[no backtrace]',)
        else:
            frames = root_first(resolve(stack))
        yield Sample(timestamp, owner, thread == 'Main Thread' or thread.startswith('Main Thread '), weight, frames)
