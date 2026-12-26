#!/usr/bin/env python3
"""Simulates launcher updates. The argument is a launcher disassembled with "apktool d -r"."""
import importlib.util
from pathlib import Path
import struct
import sys

spec = importlib.util.spec_from_file_location('build_rom', Path(__file__).resolve().parents[1] / 'build-rom.py')
b = importlib.util.module_from_spec(spec)
sys.argv, root = sys.argv[:1], Path(sys.argv[1])
spec.loader.exec_module(b)
base = b.Smali(root)
CARD = 'createDismissedTaskViewSpringAnimation'


def launcher(changes=(), drop=()):
    """A launcher in which the text of some classes is replaced."""
    smali = b.Smali.__new__(b.Smali)
    smali.files, smali.cache = {k: v for k, v in base.files.items() if k not in drop}, dict(base.cache)
    for name, old, new in changes:
        text = smali.text(name)
        assert old in text, (name, old)
        smali.cache[name] = text.replace(old, new)
    return smali


def works(title, *args, **kwargs):
    result = b.wrapped_classes(launcher(*args, **kwargs))
    assert sum(t.count(b.SUFFIX + '(') for t in result.values()) == 10, title
    print('still works:', title)


def stops(title, *args, **kwargs):
    try:
        b.wrapped_classes(launcher(*args, **kwargs))
    except b.Unsupported as error:
        print('stops:', title, '->', str(error)[:110])
    else:
        raise AssertionError(title)


works('unchanged')
works('other registers and code inside a wrapped method',
      [(b.FACTORY, '    new-instance v1, Ljava/util/ArrayList;', '    const/4 v2, 0x0\n\n    new-instance v1, Ljava/util/ArrayList;')])
works('other obfuscated library names', [(b.DISMISS, 'Lw5/r;', 'Lzz/q;')])
works('renamed private field', [(b.DISMISS, '->recentsView:', '->mView:'), (b.DISMISS, ' recentsView:', ' mView:')])
works('renamed card animation method', [(b.DISMISS, CARD, 'createCardSpring')])
works('card animation method made public', [(b.DISMISS, f'.method private final {CARD}', f'.method public final {CARD}'),
                                            (b.DISMISS, f'invoke-direct {{p0, v4}}, {b.DISMISS}->{CARD}', f'invoke-virtual {{p0, v4}}, {b.DISMISS}->{CARD}')])
stops('menu method with another signature', [(b.FACTORY, f'({b.TASK_VIEW}{b.CONTAINER})Ljava/util/List;', f'({b.TASK_VIEW})Ljava/util/List;')])
works('card binding method renamed', [(b.TASK_VIEW, 'onBind(Lcom/android/quickstep/util/', 'bindCard(Lcom/android/quickstep/util/')])
works('Clear all renamed', [(b.DISMISS, ' dismissAllTasks()V', ' clearEverything()V'),
                            (b.RECENTS, f'{b.DISMISS}->dismissAllTasks()V', f'{b.DISMISS}->clearEverything()V')])
stops('Clear all moved to another class', [(b.DISMISS, ' dismissAllTasks()V', ' elsewhere(I)V')])
stops('Clear all without the card animation', [(b.DISMISS, f'->{CARD}(', '->other(')])
stops('class removed', drop=[b.DISMISS])

use = '.class LTest;\n.super Ljava/lang/Object;\n' + '\n'.join(
    f'    invoke-virtual {{p0}}, {b.RECENTS}->{m}' for m in
    ['getContext()Landroid/content/Context;', 'switchToScreenshot(Ljava/lang/Runnable;)V'] * 5)
assert b.check_links({'LTest;': use}, base) == 10
RENAMED = ('switchToScreenshot(Ljava/lang/Runnable;)V', 'takeScreenshot(Ljava/lang/Runnable;)V')
for title, change in (('a method our code calls was renamed', (b.RECENTS, f'.method public {RENAMED[0]}', f'.method public {RENAMED[1]}')),
                      ('a method our code calls became private', (b.RECENTS, f'.method public {RENAMED[0]}', f'.method private {RENAMED[0]}'))):
    try:
        b.check_links({'LTest;': use}, launcher([change]))
    except b.Unsupported as error:
        print('stops:', title, '->', str(error)[-90:])
    else:
        raise AssertionError(title)

# Manifest editing, on both string encodings.
for utf8 in (True, False):
    encode = (lambda x: bytes([len(x), len(x)]) + x.encode() + b'\0') if utf8 else (lambda x: struct.pack('<H', len(x)) + x.encode('utf-16le') + b'\0\0')
    texts, data, offsets = ['name', 'a.b', 'uses-permission'], b'', b''
    for text in texts:
        offsets += struct.pack('<I', len(data))
        data += encode(text)
    data += bytes(-len(data) % 4)
    pool = struct.pack('<HHIIIIII', 1, 28, 28 + len(offsets) + len(data), 3, 0, 0x100 if utf8 else 0, 28 + len(offsets), 0) + offsets + data
    start = struct.pack('<HHIIIIIHHHHHH', 0x102, 16, 56, 1, 0xffffffff, 0xffffffff, 2, 20, 20, 1, 0, 0, 0) + struct.pack('<IIIHBBI', 0xffffffff, 0, 1, 8, 0, 3, 1)
    end = struct.pack('<HHIIIII', 0x103, 16, 24, 1, 0xffffffff, 0xffffffff, 2)
    body = pool + start + end
    xml = struct.pack('<HHI', 3, 8, 8 + len(body)) + body
    assert b.permissions(b.add_permissions(xml, ['x.y', 'a.b', 'z'])) == ['a.b', 'x.y', 'z']
print('manifest editing works')
print('all passed')
