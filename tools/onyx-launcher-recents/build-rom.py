#!/usr/bin/env python3
"""Adds uninstall, lock, floating window and kill to the Recents app menu of Pixel Launcher.

The launcher's own DEX is not changed. ART uses the first definition of a class it finds, so a small
DEX is placed in front of it. That holds our code and copies of four launcher classes in which five
methods are wrapped. The copies are made from the given APK on every run, and the wrapped methods
keep their body under another name.

Nothing relies on line numbers, resource IDs, registers or obfuscated names. Methods are found by
class, signature and what calls them, everything our code uses is checked against the APK, and the build stops when
something does not match.
"""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
PACKAGE = 'com.google.android.apps.nexuslauncher'
OWN = 'onyx/launcher/recents/'
HOOK = f'L{OWN}RecentsMenu;'
SUFFIX = '$onyx'
PERMISSIONS = ('android.permission.FORCE_STOP_PACKAGES', 'com.libremobileos.permission.START_FREEFORM')

FACTORY = 'Lcom/android/quickstep/TaskOverlayFactory;'
DISMISS = 'Lcom/android/quickstep/views/RecentsDismissUtils;'
MANAGER = 'Lcom/android/systemui/shared/system/ActivityManagerWrapper;'
RECENTS = 'Lcom/android/quickstep/views/RecentsView;'
TASK_VIEW = 'Lcom/android/quickstep/views/TaskView;'
ORIENTATION = 'Lcom/android/quickstep/util/RecentsOrientedState;'
CONTAINER = 'Lcom/android/quickstep/views/TaskContainer;'
CLEAR_ALL_EVENT = 'LAUNCHER_TASK_CLEAR_ALL'

METHOD = re.compile(r'^\.method (?P<flags>(?:[a-z-]+ )*)(?P<name>[^\s(]+)\((?P<args>[^)]*)\)(?P<ret>\S+)\n.*?^\.end method\n?', re.M | re.S)
FIELD = re.compile(r'^\.field (?P<flags>(?:[a-z-]+ )*)(?P<name>[^\s:]+):(?P<type>\S+)', re.M)


class Unsupported(Exception):
    """The launcher changed in a way that needs a look at this patch."""


def sha(data):
    return hashlib.sha256(data).hexdigest()


def run(command, capture=False):
    result = subprocess.run([str(part) for part in command], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f'{Path(str(command[0])).name} failed:\n{result.stdout[-4000:]}')
    return result.stdout if capture else None


class Smali:
    """The disassembled classes of an APK, by descriptor."""

    def __init__(self, root):
        self.files = {}
        for directory in sorted(root.glob('smali*'), key=lambda p: (len(p.name), p.name)):
            for path in directory.rglob('*.smali'):
                self.files.setdefault('L' + path.relative_to(directory).as_posix()[:-6] + ';', path)
        self.cache = {}

    def text(self, name):
        if name not in self.files:
            raise Unsupported(f'Class not found: {name}')
        if name not in self.cache:
            self.cache[name] = self.files[name].read_text()
        return self.cache[name]

    def parents(self, name):
        text = self.text(name)
        return re.findall(r'^\.super (\S+)', text, re.M) + re.findall(r'^\.implements (\S+)', text, re.M)

    def lookup(self, name, matches):
        """Finds a member in a class or what it inherits from. None when that leaves the APK."""
        if name not in self.files:
            return None
        found = [m for m in matches(self.text(name))]
        if found:
            return found[0]
        results = [self.lookup(parent, matches) for parent in self.parents(name)]
        return next((r for r in results if r), None if None in results else False)


def methods(text):
    return {f"{m['name']}({m['args']}){m['ret']}": m for m in METHOD.finditer(text)}


def pick(text, owner, name, args, ret=None, callers=''):
    """Picks a method by signature and what calls it, then by name if that leaves a choice."""
    fits = [m for m in METHOD.finditer(text) if m['args'] == args and (m['ret'] == ret if ret else m['ret'][0] == 'L')
            and 'static' not in m['flags'].split() and 'abstract' not in m['flags'].split() and m['name'] != '<init>']
    called = [m for m in fits if f"{owner}->{m['name']}({m['args']}){m['ret']}" in callers]
    for choice in (called, [m for m in called or fits if m['name'] == name]):
        if len(choice) == 1:
            if choice[0]['name'] != name:
                print(f"note: {owner}->{name} is now called {choice[0]['name']}")
            return choice[0]
    raise Unsupported(f'{owner}->{name}({args}){ret or "L...;"} not found: {len(fits)} methods have that signature')


def wrap(text, owner, method, body):
    """Renames a method and puts a wrapper with the original name in front of it."""
    name, signature = method['name'], f"({method['args']}){method['ret']}"
    kept = method.group().replace(f"{name}{signature}", f"{name}{SUFFIX}{signature}", 1)
    call = 'invoke-direct' if 'private' in method['flags'].split() else 'invoke-virtual'
    flags = ' '.join(f for f in method['flags'].split() if f in ('public', 'private', 'protected', 'final'))
    code = body.format(original=f'{{registers}}, {owner}->{name}{SUFFIX}{signature}', call=call, hook=HOOK, owner=owner)
    registers = 'p0' + ''.join(f', p{i + 1}' for i in range(len(re.findall(r'\[*(?:L[^;]+;|[A-Z])', method['args']))))
    code = code.replace('{registers}', '{' + registers + '}')
    wrapper = f'.method {flags} {name}{signature}\n{code}.end method\n\n'
    return text.replace(method.group(), wrapper + kept, 1)


def wrapped_classes(smali):
    result = {}

    text = smali.text(FACTORY)
    menu = pick(text, FACTORY, 'getEnabledShortcuts', TASK_VIEW + CONTAINER, 'Ljava/util/List;')
    result[FACTORY] = wrap(text, FACTORY, menu, f'''    .locals 1
    {{call}} {{original}}
    move-result-object v0
    invoke-static {{{{v0, p1, p2}}}}, {{hook}}->shortcuts(Ljava/util/List;{TASK_VIEW}{CONTAINER})Ljava/util/List;
    move-result-object v0
    return-object v0
''')

    text = smali.text(DISMISS)
    views = [f for f in FIELD.finditer(text) if f['type'] == RECENTS and 'static' not in f['flags'].split()]
    if len(views) != 1:
        raise Unsupported(f'{DISMISS} has {len(views)} RecentsView fields')
    # The button logs this event, which is part of Google's statistics and does not get renamed.
    button = ''.join(m.group() for m in METHOD.finditer(smali.text(RECENTS)) if f'->{CLEAR_ALL_EVENT}:' in m.group())
    clear = pick(text, DISMISS, 'dismissAllTasks', '', 'V', button)
    card = pick(text, DISMISS, 'createDismissedTaskViewSpringAnimation', TASK_VIEW, callers=clear.group())
    if f"->{card['name']}({card['args']}){card['ret']}" not in clear.group():
        raise Unsupported('Clear all does not animate its cards with the expected method')
    if not re.search(r'if-(eq|ne)z', clear.group().split(f"->{card['name']}(")[1]):
        raise Unsupported('Clear all does not expect cards without an animation')
    text = wrap(text, DISMISS, clear, f'''    .locals 1
    iget-object v0, p0, {{owner}}->{views[0]['name']}:{RECENTS}
    invoke-static {{{{v0}}}}, {{hook}}->beforeClearAll({RECENTS})Z
    move-result v0
    if-eqz v0, :skip
    {{call}} {{original}}
    invoke-static {{{{}}}}, {{hook}}->afterClearAll()V
    :skip
    return-void
''')
    text = wrap(text, DISMISS, card, f'''    .locals 1
    invoke-static {{{{p1}}}}, {{hook}}->keepsCard({TASK_VIEW})Z
    move-result v0
    if-eqz v0, :animate
    const/4 v0, 0x0
    return-object v0
    :animate
    {{call}} {{original}}
    move-result-object v0
    return-object v0
''')
    result[DISMISS] = text

    text = smali.text(TASK_VIEW)
    bind = pick(text, TASK_VIEW, 'onBind', ORIENTATION + FACTORY, 'V', text)
    result[TASK_VIEW] = wrap(text, TASK_VIEW, bind, f'''    .locals 0
    {{call}} {{original}}
    invoke-static {{{{p0}}}}, {{hook}}->showLockState({TASK_VIEW})V
    return-void
''')

    text = smali.text(MANAGER)
    cleared = ''.join(path.read_text() for name, path in smali.files.items() if name.startswith(DISMISS[:-1]))
    remove = pick(text, MANAGER, 'removeAllRecentTasks', '', 'V', cleared)
    result[MANAGER] = wrap(text, MANAGER, remove, f'''    .locals 1
    invoke-static {{{{p0}}}}, {{hook}}->removeUnlockedTasks({MANAGER})Z
    move-result v0
    if-nez v0, :done
    {{call}} {{original}}
    :done
    return-void
''')
    callers = [name for name, path in smali.files.items() if name != MANAGER
               and f"{MANAGER}->{remove['name']}()V" in path.read_text()]
    if not callers or any(not name.startswith(DISMISS[:-1]) for name in callers):
        raise Unsupported(f'Removing all tasks is used outside of Clear all: {callers}')
    return result


def check_links(own, smali):
    """Every launcher class, method and field that our code uses has to exist in this launcher."""
    checked = 0
    for name, text in own.items():
        for parent in re.findall(r'^\.(?:super|implements) (Lcom/android/\S+)', text, re.M):
            for method in METHOD.finditer(smali.text(parent)):
                if 'abstract' in method['flags'].split():
                    raise Unsupported(f'{parent} has a new abstract method: {method["name"]}')
        for owner, member in re.findall(r'(Lcom/android/(?:launcher3|quickstep|systemui)[^;\s]*;)->([^\s,}]+)', text):
            checked += 1
            if '(' in member:
                found = smali.lookup(owner, lambda t, m=member: [methods(t)[m]] if m in methods(t) else [])
            else:
                found = smali.lookup(owner, lambda t, m=member: [f for f in FIELD.finditer(t) if f"{f['name']}:{f['type']}" == m])
            if found is False or found is None and not inherited(owner, member, smali):
                raise Unsupported(f'{name} uses {owner}->{member}, which this launcher does not have')
            if found and 'private' in found['flags'].split():
                raise Unsupported(f'{owner}->{member} is private now')
        for used in set(re.findall(r'Lcom/android/(?:launcher3|quickstep|systemui)[^;\s]*;', text)):
            smali.text(used)
    if checked < 10:
        raise RuntimeError('Link check found too little to check')
    return checked


def inherited(owner, member, smali):
    """Whether our code got a member from an Android class, like View.getContext(). The compiler has
    checked those. What the stubs declare has to come from the launcher itself."""
    while owner in smali.files:
        stub = HERE / 'stubs' / (owner[1:-1].split('$')[0] + '.java')
        if stub.exists() and re.search(rf"\b{re.escape(re.split(r'[(:]', member)[0])}\b", stub.read_text()):
            return False
        owner = smali.parents(owner)[0]
    return owner.startswith('Landroid/') and '(' in member


# Binary manifest

def read_length(data, offset, utf8):
    value = data[offset] if utf8 else struct.unpack_from('<H', data, offset)[0]
    step, top = (1, 0x80) if utf8 else (2, 0x8000)
    if value & top:
        low = data[offset + 1] if utf8 else struct.unpack_from('<H', data, offset + 2)[0]
        return (value & (top - 1)) << (8 * step) | low, offset + 2 * step
    return value, offset + step


def read_strings(pool):
    header = struct.unpack_from('<H', pool, 2)[0]
    count, _, flags, start = struct.unpack_from('<IIII', pool, 8)
    utf8, strings = bool(flags & 0x100), []
    for index in range(count):
        position = start + struct.unpack_from('<I', pool, header + 4 * index)[0]
        size, position = read_length(pool, position, utf8)
        if utf8:
            size, position = read_length(pool, position, True)
            strings.append(pool[position:position + size].decode())
        else:
            strings.append(pool[position:position + 2 * size].decode('utf-16le'))
    return strings, utf8


def add_strings(pool, new):
    """Appends strings, so that all existing indices stay valid."""
    strings, utf8 = read_strings(pool)
    header = struct.unpack_from('<H', pool, 2)[0]
    count, styles, flags, start, styles_start = struct.unpack_from('<IIIII', pool, 8)
    end = styles_start or len(pool)
    offsets, data = pool[header:header + 4 * count], bytearray(pool[start:end])
    for text in new:
        offsets += struct.pack('<I', len(data))
        if any(len(text) > 0x7f for text in new) or not text.isascii():
            raise ValueError('Unsupported string')
        data += bytes([len(text), len(text)]) + text.encode() + b'\0' if utf8 else struct.pack('<H', len(text)) + text.encode('utf-16le') + b'\0\0'
    data += bytes(-len(data) % 4)
    rest = pool[header + 4 * count:start]
    shift = 4 * len(new)
    result = bytearray(pool[:header] + offsets + rest + data + pool[end:])
    struct.pack_into('<I', result, 4, len(result))
    struct.pack_into('<IIIII', result, 8, count + len(new), styles, flags & ~1, start + shift,
                     start + shift + len(data) if styles_start else 0)
    if read_strings(bytes(result))[0] != strings + list(new):
        raise ValueError('String pool verification failed')
    return bytes(result)


def chunks(xml):
    offset = struct.unpack_from('<H', xml, 2)[0]
    while offset < len(xml):
        kind, _, size = struct.unpack_from('<HHI', xml, offset)
        yield kind, offset, size
        offset += size


def permissions(xml):
    result, strings = [], None
    for kind, offset, size in chunks(xml):
        if kind == 1:
            strings = read_strings(xml[offset:offset + size])[0]
        elif kind == 0x102 and strings[struct.unpack_from('<I', xml, offset + 20)[0]] == 'uses-permission':
            start, width, count = struct.unpack_from('<HHH', xml, offset + 24)
            for index in range(count):
                attribute = struct.unpack_from('<IIIHBBI', xml, offset + 16 + start + index * width)
                if strings[attribute[1]] == 'name':
                    result.append(strings[attribute[2]])
    return result


def add_permissions(xml, wanted):
    """Adds permissions by repeating an existing <uses-permission> element with another name."""
    before = permissions(xml)
    missing = [name for name in wanted if name not in before]
    if not missing:
        return xml
    pool, template, strings = None, None, None
    walk = list(chunks(xml))
    for index, (kind, offset, size) in enumerate(walk):
        if kind == 1:
            pool, strings = (offset, size), read_strings(xml[offset:offset + size])[0]
        elif kind == 0x102 and not template and strings[struct.unpack_from('<I', xml, offset + 20)[0]] == 'uses-permission':
            following = walk[index + 1]
            if struct.unpack_from('<H', xml, offset + 28)[0] == 1 and following[0] == 0x103:
                template = offset, size, following[2]
    if not template:
        raise Unsupported('No simple <uses-permission> element in the manifest')
    offset, size, closing = template
    element, position = xml[offset:offset + size + closing], offset + size + closing
    added = b''
    for index, _ in enumerate(missing):
        clone = bytearray(element)
        attribute = 16 + struct.unpack_from('<H', clone, 24)[0]
        struct.pack_into('<I', clone, attribute + 8, len(strings) + index)
        struct.pack_into('<I', clone, attribute + 16, len(strings) + index)
        added += clone
    new_pool = add_strings(xml[pool[0]:pool[0] + pool[1]], missing)
    result = bytearray(xml[:pool[0]] + new_pool + xml[pool[0] + pool[1]:position] + added + xml[position:])
    struct.pack_into('<I', result, 4, len(result))
    after = permissions(bytes(result))
    if sorted(after) != sorted(before + missing):
        raise ValueError('Manifest verification failed')
    return bytes(result)


# APK

def eocd_offset(data):
    offset = data.rfind(b'PK\5\6')
    if offset < 0 or offset + 22 + struct.unpack_from('<H', data, offset + 20)[0] != len(data):
        raise ValueError('ZIP end record missing')
    return offset


def signing_block(data):
    directory = struct.unpack_from('<I', data, eocd_offset(data) + 16)[0]
    if data[directory - 16:directory] != b'APK Sig Block 42':
        raise ValueError('APK signing block missing')
    size = struct.unpack_from('<Q', data, directory - 24)[0]
    block = data[directory - size - 8:directory]
    if struct.unpack_from('<Q', block)[0] != size:
        raise ValueError('Damaged APK signing block')
    return block


def insert_block(data, block):
    eocd = eocd_offset(data)
    directory = struct.unpack_from('<I', data, eocd + 16)[0]
    tail = bytearray(data[eocd:])
    struct.pack_into('<I', tail, 16, directory + len(block))
    output = data[:directory] + block + data[directory:eocd] + tail
    if signing_block(output) != block:
        raise ValueError('Signing block retention failed')
    return output


def dex_name(index):
    return f'classes{index if index > 1 else ""}.dex'


def main():
    sdk = Path(os.environ.get('ANDROID_SDK_ROOT', Path.home() / 'Android/Sdk'))
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('original', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--platform', type=Path, default=sdk / 'platforms/android-37.0/android.jar')
    parser.add_argument('--build-tools', type=Path, default=sdk / 'build-tools/36.0.0')
    parser.add_argument('--apktool', default=shutil.which('apktool') or str(Path.home() / '.local/bin/apktool'))
    parser.add_argument('--keep', type=Path, help='keep the disassembled result here')
    args = parser.parse_args()
    tools = args.build_tools
    for path in (args.original, args.platform, tools / 'd8', tools / 'aapt2', tools / 'zipalign'):
        if not path.exists():
            parser.error(f'missing: {path}')

    original = args.original.read_bytes()
    block = signing_block(original)
    with tempfile.TemporaryDirectory(prefix='onyx-launcher-') as directory:
        temp = Path(directory)
        run([args.apktool, 'd', '-f', '-r', '-o', temp / 'original', args.original])
        smali = Smali(temp / 'original')
        if any(name.startswith('L' + OWN) for name in smali.files):
            raise Unsupported('This launcher is patched already')
        wrapped = wrapped_classes(smali)

        # Compile our code against stubs of the launcher classes.
        stubs, classes = temp / 'stubs', temp / 'classes'
        for output, path, sources in ((stubs, args.platform, HERE / 'stubs'),
                                      (classes, f'{args.platform}:{stubs}', HERE / 'src')):
            output.mkdir()
            run(['javac', '-nowarn', '--release', '17', '-d', output, '-cp', path, *sorted(sources.rglob('*.java'))])
        run(['jar', 'cf', temp / 'stubs.jar', '-C', stubs, '.'])
        run([tools / 'd8', '--release', '--min-api', '34', '--lib', args.platform, '--classpath', temp / 'stubs.jar',
             '--output', temp, *sorted(classes.rglob('*.class'))])
        with zipfile.ZipFile(args.original) as base, zipfile.ZipFile(temp / 'own.apk', 'w') as own:
            own.writestr('AndroidManifest.xml', base.read('AndroidManifest.xml'))
            own.write(temp / 'classes.dex', 'classes.dex')
        front = temp / 'front'
        run([args.apktool, 'd', '-f', '-r', '-o', front, temp / 'own.apk'])
        own = {name: path.read_text() for name, path in Smali(front).files.items()}
        if not own or any(not name.startswith('L' + OWN) for name in own):
            raise RuntimeError('Unexpected classes next to our code')
        checked = check_links(own, smali)

        for name, text in wrapped.items():
            path = front / 'smali' / (name[1:-1] + '.smali')
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        run([args.apktool, 'b', '-o', temp / 'front.apk', front])
        with zipfile.ZipFile(temp / 'front.apk') as built:
            dexes = [name for name in built.namelist() if name.endswith('.dex')]
            if dexes != ['classes.dex']:
                raise RuntimeError(f'Expected one DEX, got {dexes}')
            front_dex = built.read('classes.dex')

        # Our DEX goes first, and the launcher's move back by one without a change.
        expected = {}
        with zipfile.ZipFile(args.original) as base, zipfile.ZipFile(temp / 'unaligned.apk', 'w') as final:
            names = base.namelist()
            if len(names) != len(set(names)):
                raise ValueError('Duplicate ZIP entries')
            count = 0
            while dex_name(count + 1) in names:
                count += 1
            if not count or len([n for n in names if re.fullmatch(r'classes\d*\.dex', n)]) != count:
                raise Unsupported('Unexpected DEX files')
            moved = {dex_name(i): dex_name(i + 1) for i in range(1, count + 1)}

            def add(info, name, data):
                target = copy.copy(info)
                target.filename = target.orig_filename = name
                if name.endswith('.dex') or name.startswith('lib/'):
                    target.compress_type = zipfile.ZIP_STORED
                final.writestr(target, data)
                expected[name] = sha(data)

            for info in base.infolist():
                data = base.read(info)
                if info.filename == dex_name(1):
                    add(info, dex_name(1), front_dex)
                if info.filename == 'AndroidManifest.xml':
                    data = add_permissions(data, PERMISSIONS)
                add(info, moved.get(info.filename, info.filename), data)
        run([tools / 'zipalign', '-f', '-P', '16', '4', temp / 'unaligned.apk', temp / 'aligned.apk'])
        output = temp / 'output.apk'
        output.write_bytes(insert_block((temp / 'aligned.apk').read_bytes(), block))
        run([tools / 'zipalign', '-c', '-P', '16', '4', output])

        # Check the result as a whole.
        with zipfile.ZipFile(output) as final, zipfile.ZipFile(args.original) as base:
            if {n: sha(final.read(n)) for n in final.namelist()} != expected:
                raise ValueError('ZIP contents changed while packaging')
            for old, new in moved.items():
                if final.read(new) != base.read(old):
                    raise ValueError(f'{old} changed')
        run([args.apktool, 'd', '-f', '-r', '-o', temp / 'result', output])
        first = Smali(temp / 'result')
        verify = {name: methods(first.text(name)) for name in wrapped}
        for name, after in verify.items():
            before = methods(smali.text(name))
            kept = {key.replace(SUFFIX + '(', '('): m for key, m in after.items() if SUFFIX + '(' in key}
            code = lambda m: re.sub(r'\s*\.line \d+|^\.method.*', '', m.group(), flags=re.M).split()
            for key, method in before.items():
                if code(kept.get(key, after[key])) != code(method):
                    raise ValueError(f'{name}->{key} changed')
            if set(after) != set(before) | {k.replace('(', SUFFIX + '(', 1) for k in kept}:
                raise ValueError(f'{name} has unexpected methods')
        badging = run([tools / 'aapt2', 'dump', 'badging', output], capture=True)
        identity = next((l for l in badging.splitlines() if l.startswith('package:')), '')
        if f"name='{PACKAGE}'" not in identity:
            raise ValueError('Not Pixel Launcher')
        for permission in PERMISSIONS:
            if f"uses-permission: name='{permission}'" not in badging:
                raise ValueError(f'{permission} is missing')
        if args.keep:
            shutil.rmtree(args.keep, ignore_errors=True)
            shutil.copytree(front, args.keep)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(output, args.output)
    print(json.dumps({'version': re.findall(r"versionCode='(\d+)' versionName='([^']*)'", identity)[0],
                      'original': sha(original), 'patched': sha(args.output.read_bytes()),
                      'wrapped methods': sum(len([k for k in m if SUFFIX in k]) for m in verify.values()),
                      'checked links': checked}, indent=2))


if __name__ == '__main__':
    try:
        main()
    except Unsupported as error:
        sys.exit(f'This launcher version needs a look at the Recents patch: {error}')
