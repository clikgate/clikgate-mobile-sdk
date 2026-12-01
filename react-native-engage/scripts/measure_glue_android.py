#!/usr/bin/env python3
"""What @clikgate/react-native-engage's own native code adds to an Android app, in bytes.

Measured from two release builds of the example app (react-native-engage/example), shrunk as an
app's release build is (R8), for one ABI: one with the package and one without it. What differs
between the two APKs is the package's own code:

  classes  the dex files: the glue's Kotlin classes and the Java interfaces React Native generates
           for it, after R8;
  native   the native libraries for the ABI: the C++ React Native generates for the package's
           module and its place view, in the app's own libappmodules.so.

The native Clikgate Engage add-on has a budget of its own and is not counted: both builds hold it
whole (example/android/app/proguard-measure.pro), so it weighs the same in both.

Build both first (in example/android; the Clikgate SDK and the add-on from Maven local):

  ./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a -Pclikgate.measure=true
  cp app/build/outputs/apk/release/app-release.apk "$OUT/with.apk"
  cp app/build/outputs/mapping/release/mapping.txt "$OUT/with.txt"
  rm -rf build/generated/autolinking     # the list of linked packages is kept from build to build
  CLIKGATE_MEASURE_WITHOUT=1 ./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a -Pclikgate.measure=true
  cp app/build/outputs/apk/release/app-release.apk "$OUT/without.apk"
  cp app/build/outputs/mapping/release/mapping.txt "$OUT/without.txt"

Then:

  scripts/measure_glue_android.py --with "$OUT/with.apk" --with-mapping "$OUT/with.txt" \\
      --without "$OUT/without.apk" --without-mapping "$OUT/without.txt" [--abi arm64-v8a] [--json]

and give the two numbers to scripts/check_size.mjs (--android-classes, --android-native).

It fails, with the reason, when a build wasn't shrunk (no R8 mapping), when the package is
missing from the first build or present in the second, when the add-on isn't held whole in both,
or when the two builds' JavaScript differs.
"""
import argparse
import json
import re
import sys
import zipfile

GLUE = 'com.clikgate.reactnative.messages.'
PACKAGE_CLASS = GLUE + 'ClikgateMessagesPackage'
ADDON = 'com.clikgate.messages.'


def fail(message):
    sys.stderr.write(f'measure_glue_android: {message}\n')
    sys.exit(2)


def entries(path):
    """The files of an APK: name to size as it is once installed."""
    try:
        with zipfile.ZipFile(path) as apk:
            return {info.filename: info.file_size for info in apk.infolist() if not info.is_dir()}
    except (OSError, zipfile.BadZipFile) as error:
        fail(f'{path} is not an APK ({error})')


def classes_of(path):
    """The classes R8 kept or renamed, by their names before R8, from its mapping file."""
    try:
        text = open(path, encoding='utf-8', errors='replace').read()
    except OSError as error:
        fail(f'no R8 mapping at {path}: the build was not shrunk ({error})')
    kept = set(re.findall(r'^([\w.$]+) -> [\w.$]+:$', text, re.M))
    if not kept:
        fail(f'{path} is not an R8 mapping: the build was not shrunk')
    return kept


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--with', dest='with_apk', required=True, help='the release APK with the package')
    parser.add_argument('--with-mapping', required=True, help="that build's R8 mapping.txt")
    parser.add_argument('--without', dest='without_apk', required=True, help='the release APK without the package')
    parser.add_argument('--without-mapping', required=True, help="that build's R8 mapping.txt")
    parser.add_argument('--abi', default='arm64-v8a')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()

    with_files, without_files = entries(args.with_apk), entries(args.without_apk)
    with_classes, without_classes = classes_of(args.with_mapping), classes_of(args.without_mapping)

    # The two builds are what they are meant to be
    if PACKAGE_CLASS not in with_classes:
        fail("the package's classes are not in the first build: it was built without the package")
    in_second = sorted(name for name in without_classes if name.startswith(GLUE))
    if in_second:
        fail(f"the package's classes are in the second build ({in_second[0]}, …): clear "
             'android/build/generated/autolinking and build it with CLIKGATE_MEASURE_WITHOUT=1')
    addon_with = {name for name in with_classes if name.startswith(ADDON)}
    addon_without = {name for name in without_classes if name.startswith(ADDON)}
    if not addon_with or addon_with != addon_without:
        fail('the native add-on is not held whole in both builds (build both with -Pclikgate.measure=true): '
             f'{len(addon_with)} of its classes in the first, {len(addon_without)} in the second')
    bundles = [name for name in with_files if name.startswith('assets/') and name.endswith('.bundle')]
    for name in bundles:
        if with_files[name] != without_files.get(name):
            fail(f"the two builds' JavaScript differs ({name}): build both from the same sources")

    prefix = f'lib/{args.abi}/'
    libraries = sorted(name for name in set(with_files) | set(without_files) if name.startswith(prefix))
    if not any(name.endswith('/libappmodules.so') for name in libraries):
        fail(f'no native libraries for {args.abi} in the APKs: build with -PreactNativeArchitectures={args.abi}')
    dex = sorted(name for name in set(with_files) | set(without_files) if re.fullmatch(r'classes\d*\.dex', name))

    def difference(names):
        return {name: with_files.get(name, 0) - without_files.get(name, 0) for name in names
                if with_files.get(name, 0) != without_files.get(name, 0)}

    classes, native = difference(dex), difference(libraries)
    # Whatever else differs is said, and isn't counted as either
    other = {name: size for name, size in difference(sorted(set(with_files) | set(without_files))).items()
             if name not in classes and name not in native}
    report = {
        'abi': args.abi,
        'classes_bytes': sum(classes.values()),
        'native_bytes': sum(native.values()),
        'total_bytes': sum(classes.values()) + sum(native.values()),
        'classes_by_file': classes,
        'native_by_file': {name[len(prefix):]: size for name, size in native.items()},
        'glue_classes_kept': len([name for name in with_classes if name.startswith(GLUE)]),
        'other_differences': other,
    }
    if args.json:
        print(json.dumps(report, indent=2))
        return
    print('Classes (after R8, both builds):'.ljust(46) + f"{report['classes_bytes']:7d} bytes ({report['classes_bytes'] / 1024:.1f} KB)")
    for name, size in classes.items():
        print(f'    {name:28}{size:+8d}')
    print(f'Native libraries ({args.abi}):'.ljust(46) + f"{report['native_bytes']:7d} bytes ({report['native_bytes'] / 1024:.1f} KB)")
    for name, size in report['native_by_file'].items():
        print(f'    {name:28}{size:+8d}')
    print('Native glue on Android:'.ljust(46) + f"{report['total_bytes']:7d} bytes ({report['total_bytes'] / 1024:.1f} KB)")
    for name, size in other.items():
        print(f'    (also differs, not counted: {name} {size:+d})')
    print(f"For scripts/check_size.mjs: --android-classes {report['classes_bytes']} --android-native {report['native_bytes']}")


if __name__ == '__main__':
    main()
