#!/usr/bin/env python3
"""What @clikgate/react-native-engage's own native code adds to an iOS app, in bytes.

The native Clikgate Engage add-on it is built on has a budget of its own and is not counted here.
With CocoaPods the add-on is compiled into this package's pod, from ios/BundledSDK (scripts/
bundle_ios_sdk.py at the root of the repository writes it); the objects of those files are reported
as `bundled_bytes` and are not part of the total. What is counted, from the linker's map of a release build of the example app
for arm64 (so after unused code was dropped):

  glue       the objects of this package's pod (the module, the place's view and the Swift
             behind them);
  generated  the objects React Native generates for this package's module and view (they are
             compiled in the ReactCodegen pod; an object is this package's when it holds a symbol
             that names its module or view).

Build the example for a device first, with the map file (after `npm run pods` in example/):

  cd example/ios && xcodebuild -workspace ClikgateEngageExample.xcworkspace \\
    -scheme ClikgateEngageExample -configuration Release -sdk iphoneos \\
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \\
    LD_GENERATE_MAP_FILE=YES LD_MAP_FILE_PATH="$PWD/build/linkmap.txt" build

Then:

  scripts/measure_glue_ios.py example/ios/build/linkmap.txt [--json]

and give the total to scripts/check_size.mjs (--ios-native).
"""
import collections
import json
import pathlib
import re
import sys

GLUE = re.compile(r'clikgate[-_]react[-_]native[-_]engage|ClikgateReactNativeEngage')
GENERATED = re.compile(r'ClikgatePlaceView|NativeClikgateMessages|RNClikgateMessagesSpec')
SYMBOL = re.compile(r'^0x[0-9A-Fa-f]+\s+0x([0-9A-Fa-f]+)\s+\[\s*(\d+)\]\s+(.*)$')
OBJECT = re.compile(r'^\[\s*(\d+)\]\s+(.*)$')
STEM = re.compile(r'([^/()]+)\.o\)?$')
PACKAGE_IOS = pathlib.Path(__file__).resolve().parent.parent / 'ios'


def bundled_stems():
    """The names (without .swift) of the add-on's files in ios/BundledSDK; none is also a file of the glue."""
    bundled = {p.stem for p in (PACKAGE_IOS / 'BundledSDK').rglob('*.swift')}
    glue = {p.stem for p in PACKAGE_IOS.glob('*.*') if p.suffix in ('.swift', '.mm', '.m')}
    if bundled & glue:
        sys.stderr.write(f'measure_glue_ios: files of the glue and of the bundled add-on share names: {sorted(bundled & glue)}\n')
        sys.exit(2)
    return bundled


def read(path):
    """The map's object files, and for each the bytes and the names of the symbols it kept."""
    objects, sizes, names = {}, collections.Counter(), collections.defaultdict(list)
    part = None
    with open(path, 'r', errors='replace') as lines:
        for line in lines:
            line = line.rstrip('\n')
            if line.startswith('#'):
                # A new part of the map, or the names of a part's columns
                for heading, name in (('# Object files:', 'objects'), ('# Sections:', 'sections'),
                                      ('# Symbols:', 'symbols'), ('# Dead Stripped Symbols:', 'dropped')):
                    if line.startswith(heading):
                        part = name
                continue
            if part == 'objects':
                found = OBJECT.match(line)
                if found:
                    objects[int(found.group(1))] = found.group(2)
            elif part == 'symbols':
                found = SYMBOL.match(line)
                if found:
                    index = int(found.group(2))
                    sizes[index] += int(found.group(1), 16)
                    names[index].append(found.group(3))
    return objects, sizes, names


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if len(args) != 1:
        sys.stderr.write(__doc__)
        sys.exit(2)
    objects, sizes, names = read(args[0])
    if not objects or not sizes:
        sys.stderr.write(f'measure_glue_ios: {args[0]} is not a linker map with symbols\n')
        sys.exit(2)

    bundled_names = bundled_stems()
    glue, generated, bundled = {}, {}, {}
    for index, path in objects.items():
        name = re.sub(r'^.*/', '', path)
        stem = STEM.search(name)
        if GLUE.search(path) and stem and stem.group(1) in bundled_names:
            bundled[name] = bundled.get(name, 0) + sizes[index]
        elif GLUE.search(path):
            glue[name] = glue.get(name, 0) + sizes[index]
        elif 'ReactCodegen' in path and any(GENERATED.search(symbol) for symbol in names[index]):
            generated[name] = generated.get(name, 0) + sizes[index]
    if not glue:
        sys.stderr.write("measure_glue_ios: the package's pod is not in this map\n")
        sys.exit(2)

    total = sum(glue.values()) + sum(generated.values())
    report = {
        'glue_bytes': sum(glue.values()),
        'generated_bytes': sum(generated.values()),
        'total_bytes': total,
        'bundled_bytes': sum(bundled.values()),
        'glue_objects': dict(sorted(glue.items(), key=lambda item: -item[1])),
        'generated_objects': dict(sorted(generated.items(), key=lambda item: -item[1])),
    }
    if '--json' in sys.argv:
        print(json.dumps(report, indent=2))
        return
    print("The package's pod:".ljust(40) + f"{report['glue_bytes']:7d} bytes ({report['glue_bytes'] / 1024:.1f} KB)")
    for name, size in report['glue_objects'].items():
        print(f'    {size:7d}  {name}')
    print('Generated for its module and view:'.ljust(40) + f"{report['generated_bytes']:7d} bytes ({report['generated_bytes'] / 1024:.1f} KB)")
    for name, size in report['generated_objects'].items():
        print(f'    {size:7d}  {name}')
    print('The bundled add-on (not counted):'.ljust(40) + f"{report['bundled_bytes']:7d} bytes ({report['bundled_bytes'] / 1024:.1f} KB)")
    print('Native glue on iOS:'.ljust(40) + f'{total:7d} bytes ({total / 1024:.1f} KB)')
    print(f'For scripts/check_size.mjs: --ios-native {total}')


if __name__ == '__main__':
    main()
