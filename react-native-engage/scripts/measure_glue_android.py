#!/usr/bin/env python3
"""What @clikgate/react-native-engage's own native code adds to an Android app, in bytes.

The native Clikgate Engage add-on it is built on has a budget of its own and is not counted here.
Two parts are measured, from the example app's build (react-native-engage/example):

  classes  the glue's Kotlin classes and the Java interfaces React Native generates for it, after
           the shrinker an app's release build runs (R8, with the rules React Native ships and a
           reference to the package class as an app's generated package list has it). Where R8
           isn't installed or doesn't run they are only converted for release (d8), and the
           result says so: that number is an upper limit.
  native   what the C++ React Native generates for the module and the place's view adds to the
           app's own native library (libappmodules.so) for one ABI: that library built as a
           release build builds it (-O2, unused sections dropped, stripped), with the add-on and
           without it. The difference is the add-on's share.

Build the example first, for the ABI to measure:

  cd example/android && ./gradlew assembleDebug -PreactNativeArchitectures=arm64-v8a

Then:

  scripts/measure_glue_android.py [--example DIR] [--abi arm64-v8a] [--json]

and give the two numbers to scripts/check_size.mjs (--android-classes, --android-native).
Needs ANDROID_HOME (or ANDROID_SDK_ROOT), and the NDK the build used.
"""
import argparse
import glob
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CODEGEN = 'RNClikgateMessagesSpec'
PACKAGE_CLASS = 'com.clikgate.reactnative.messages.ClikgateMessagesPackage'


def fail(message):
    sys.stderr.write(f'measure_glue_android: {message}\n')
    sys.exit(2)


def run(command, **kwargs):
    return subprocess.run(command, check=True, **kwargs)


def one(pattern, what):
    found = sorted(glob.glob(pattern, recursive=True))
    if not found:
        fail(f'{what} not found ({pattern}). Build the example first.')
    return found[-1]


def sdk_dir():
    for name in ('ANDROID_HOME', 'ANDROID_SDK_ROOT'):
        value = os.environ.get(name)
        if value and os.path.isdir(value):
            return value
    fail('set ANDROID_HOME to the Android SDK')


def newest(pattern):
    found = glob.glob(pattern)
    key = lambda p: [int(n) for n in re.findall(r'\d+', os.path.basename(os.path.dirname(p)))]
    return sorted(found, key=key)[-1] if found else None


def measure_classes(work, commands):
    """The glue's classes as a release build has them. Returns (bytes, how)."""
    jar = one(
        os.path.join(ROOT, 'android', 'build', 'intermediates', 'runtime_library_classes_jar', 'debug', '**', 'classes.jar'),
        "the glue's classes",
    )
    sdk = sdk_dir()
    platform = newest(os.path.join(sdk, 'platforms', 'android-*', 'android.jar'))
    if platform is None:
        fail('no Android platform in the SDK')
    out = os.path.join(work, 'dex')
    os.makedirs(out)
    r8 = os.path.join(sdk, 'cmdline-tools', 'latest', 'bin', 'r8')
    # React Native's own classes and the rules it gives every app, from the library the build used
    react = None
    for entry in commands:
        found = re.search(r'(\S*/react-android-[^/\s]+)/prefab/', entry['command'])
        if found:
            react = found.group(1)
            break
    shrunk = False
    if os.path.exists(r8) and react and os.path.exists(os.path.join(react, 'proguard.txt')):
        rules = os.path.join(work, 'app.pro')
        with open(rules, 'w') as f:
            f.write('-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod\n')
            f.write(f'-keep class {PACKAGE_CLASS} {{ public <init>(); public *; }}\n')
            f.write('-keep class kotlin.Metadata { *; }\n')
            f.write('-dontwarn **\n')
        command = [r8, '--release', '--min-api', '24', '--lib', platform, '--output', out,
                   '--pg-conf', os.path.join(react, 'proguard.txt'), '--pg-conf', rules]
        classes = os.path.join(react, 'jars', 'classes.jar')
        if os.path.exists(classes):
            command += ['--classpath', classes]
        done = subprocess.run(command + [jar], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        shrunk = done.returncode == 0 and os.path.exists(os.path.join(out, 'classes.dex'))
    if shrunk:
        how = 'after R8'
    else:
        d8 = newest(os.path.join(sdk, 'build-tools', '*', 'd8'))
        if d8 is None:
            fail('neither r8 (cmdline-tools) nor d8 (build-tools) is in the SDK')
        run([d8, '--release', '--min-api', '24', '--lib', platform, '--output', out, jar],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        how = 'not shrunk (R8 did not run here): an upper limit'
    return os.path.getsize(os.path.join(out, 'classes.dex')), how


def release_object(entry, out, source=None, name=None, extra=()):
    """Compiles one file of the app's native library as a release build does."""
    args = shlex.split(entry['command'])
    target = os.path.join(out, f"{name or os.path.basename(entry['file'])}.{abs(hash(entry['file'])) % 99991}.o")
    kept, skip = [], False
    for arg in args:
        if skip:
            skip = False
            continue
        if arg in ('-g', '-fno-limit-debug-info'):
            continue
        if arg in ('-o', '-c'):
            skip = True
            continue
        kept.append(arg)
    run(kept + list(extra) + ['-O2', '-DNDEBUG', '-o', target, '-c', source or entry['file']], cwd=entry['directory'])
    return target


def measure_native(work, cxx, commands):
    """The add-on's share of the app's libappmodules.so. Returns (bytes, by section)."""
    ninja = open(os.path.join(cxx, 'build.ninja')).read()
    link = re.search(r'^build (\S*libappmodules\.so): \S+ ([^|\n]*)', ninja, re.M)
    if not link:
        fail('libappmodules.so is not in this build')
    linked = {os.path.normpath(os.path.join(cxx, o)) for o in link.group(2).split()}
    app = []
    for entry in commands:
        output = re.search(r' -o (\S+)', entry['command'])
        if output and os.path.normpath(os.path.join(entry['directory'], output.group(1))) in linked:
            app.append(entry)
    auto = [e for e in app if e['file'].endswith('autolinking.cpp')]
    mine = [e for e in app if f'/{CODEGEN}' in e['file'].replace(os.sep, '/')]
    if len(auto) != 1 or not mine:
        fail("the add-on's generated C++ is not part of this build's libappmodules.so")
    rest = [e for e in app if e not in mine and e is not auto[0]]

    # The same autolinking source without the add-on: its includes, its module and its view
    kept, lines, i = [], open(auto[0]['file']).read().split('\n'), 0
    while i < len(lines):
        line = lines[i]
        if f'auto module_{CODEGEN} ' in line:
            i += 4  # the provider's call, the test, the return and the closing brace
            continue
        if CODEGEN not in line and 'ClikgatePlaceViewComponentDescriptor' not in line:
            kept.append(line)
        i += 1
    without = os.path.join(work, 'autolinking_without.cpp')
    with open(without, 'w') as f:
        f.write('\n'.join(kept))
    if 'Clikgate' in '\n'.join(kept).replace('RNClikgateSpec', ''):
        fail('could not take the add-on out of autolinking.cpp: its form has changed')

    objects = os.path.join(work, 'objects')
    os.makedirs(objects)
    with ThreadPoolExecutor(max_workers=3) as pool:
        rest_objects = list(pool.map(lambda e: release_object(e, objects), rest))
        mine_objects = list(pool.map(lambda e: release_object(e, objects), mine))
    with_auto = release_object(auto[0], objects, name='autolinking_with')
    without_auto = release_object(auto[0], objects, source=without, name='autolinking_without',
                                  extra=['-I', os.path.dirname(auto[0]['file'])])

    first = shlex.split(auto[0]['command'])
    clang, tools = first[0], os.path.dirname(first[0])
    target = [a for a in first if a.startswith('--target=') or a.startswith('--sysroot=')]
    libraries = sorted({w for w in ninja.split() if w.startswith('/') and w.endswith('.so') and 'libappmodules' not in w})

    def build(name, parts):
        library = os.path.join(work, name)
        run([clang] + target + ['-shared', '-fPIC', '-O2', '-Wl,--gc-sections', '-Wl,-z,max-page-size=16384',
                               '-Wl,--build-id=sha1', '-Wl,--no-rosegment', '-Wl,--no-undefined',
                               '-Wl,-soname,libappmodules.so', '-o', library] + parts + libraries + ['-latomic', '-lm'])
        stripped = library + '.stripped'
        run([os.path.join(tools, 'llvm-strip'), '--strip-unneeded', '-o', stripped, library])
        table = subprocess.run([os.path.join(tools, 'llvm-size'), '-A', stripped], capture_output=True, text=True).stdout
        sections = {m.group(1): int(m.group(2)) for m in re.finditer(r'^(\.\S+)\s+(\d+)\s+\d+$', table, re.M)}
        return os.path.getsize(stripped), sections

    with_size, with_sections = build('libappmodules_with.so', rest_objects + mine_objects + [with_auto])
    without_size, without_sections = build('libappmodules_without.so', rest_objects + [without_auto])
    by_section = {}
    for name in sorted(set(with_sections) | set(without_sections)):
        change = with_sections.get(name, 0) - without_sections.get(name, 0)
        if change and name not in ('.bss', '.comment', '.relro_padding'):
            by_section[name] = change
    return with_size - without_size, by_section


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--example', default=os.path.join(ROOT, 'example'))
    parser.add_argument('--abi', default='arm64-v8a')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()

    # The folder the native build ran in (the tooling's own copy of the commands has no build file)
    cxx = os.path.dirname(one(
        os.path.join(args.example, 'android', 'app', '.cxx', '*', '*', args.abi, 'build.ninja'),
        f"the example's native build for {args.abi}",
    ))
    commands = json.load(open(os.path.join(cxx, 'compile_commands.json')))
    work = tempfile.mkdtemp(prefix='clikgate-engage-glue-')
    try:
        classes, how = measure_classes(work, commands)
        native, by_section = measure_native(work, cxx, commands)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    report = {
        'abi': args.abi,
        'classes_bytes': classes,
        'classes_measured': how,
        'native_bytes': native,
        'native_by_section': by_section,
        'total_bytes': classes + native,
    }
    if args.json:
        print(json.dumps(report, indent=2))
        return
    print(f'Classes ({how}):'.ljust(52) + f'{classes:7d} bytes ({classes / 1024:.1f} KB)')
    print(f'Generated C++ in libappmodules.so ({args.abi}):'.ljust(52) + f'{native:7d} bytes ({native / 1024:.1f} KB)')
    for name, change in sorted(by_section.items(), key=lambda item: -item[1]):
        print(f'    {name:22}{change:+8d}')
    print('Native glue on Android:'.ljust(52) + f'{classes + native:7d} bytes ({(classes + native) / 1024:.1f} KB)')
    print(f'For scripts/check_size.mjs: --android-classes {classes} --android-native {native}')


if __name__ == '__main__':
    main()
