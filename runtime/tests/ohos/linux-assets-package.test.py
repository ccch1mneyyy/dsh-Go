#!/usr/bin/env python3
"""Real asset copies/ZIPs and pre-SDK HAP staging; small data is not a guest image."""
import gzip
import hashlib
import importlib.util
import io
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import warnings
import zipfile

ROOT = Path(os.environ.get('OHOS_LINUX_ASSETS_SOURCE', Path(__file__).resolve().parents[3]))
PREFIX = 'runtime/ohos/linux/assets/'
NAMES = ('install-manifest.json', 'bbl64.bin', 'kernel-riscv64.bin',
         'tools.block', 'bootstrap.ext4.gz', 'empty.ext4.gz')
ARCHIVE = {'url': 'https://repo.huaweicloud.com/alpine/v3.24/releases/riscv64/alpine-minirootfs-3.24.4-riscv64.tar.gz',
           'bytes': 3451625, 'sha256': '010683db6c73b3ad1c334fc8f93f64ae748ef67ae6d69e964929aeaf8517bff3'}


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'runtime/ohos/package' / (name + '.py'))
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def sha(data):
    return hashlib.sha256(data).hexdigest()


def fixture(directory):
    directory.mkdir()
    content = {'bbl64.bin': b'approved bios data', 'kernel-riscv64.bin': b'approved kernel data',
               'tools.block': gzip.compress(b'opaque tools archive fixture', mtime=0)}
    content['tools.block'] += b'\0' * (-len(content['tools.block']) % 512)
    expanded = {'bootstrap': b'bootstrap image fixture' * 1024, 'empty': b'\0' * 32768}
    for key, data in expanded.items():
        content[key + '.ext4.gz'] = gzip.compress(data, mtime=0)
    manifest = {'archive': dict(ARCHIVE)}
    for key, name in [('bios', 'bbl64.bin'), ('kernel', 'kernel-riscv64.bin'),
                      ('tools', 'tools.block'), ('bootstrap', 'bootstrap.ext4.gz'), ('empty', 'empty.ext4.gz')]:
        data = content[name]
        (directory / name).write_bytes(data)
        manifest[key] = {'path': name, 'bytes': len(data), 'sha256': sha(data)}
        if key in expanded:
            manifest[key].update(expandedBytes=len(expanded[key]), expandedSha256=sha(expanded[key]))
    write_manifest(directory, manifest)
    return manifest


def write_manifest(directory, value):
    (directory / NAMES[0]).write_text(json.dumps(value, indent=2) + '\n')


def runtime_zip(directory=None, omit=(), extra=(), root_manifest=None, omit_root=False):
    output = io.BytesIO()
    members = [(PREFIX + name, (directory / name).read_bytes()) for name in NAMES if directory and name not in omit]
    if root_manifest is None:
        root_manifest = {'files': [{'path': name, 'size': len(data), 'sha256': sha(data)}
                                  for name, data in members]}
    with warnings.catch_warnings(), zipfile.ZipFile(output, 'w') as archive:
        warnings.simplefilter('ignore', UserWarning)
        if not omit_root:
            archive.writestr('manifest.json', json.dumps(root_manifest))
        for name, data in members:
            archive.writestr('files/' + name, data)
        for name, data in extra:
            archive.writestr(name, data)
    return output.getvalue()


class AssetTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='linux-assets-package-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.assets = self.root / 'assets'
        self.manifest = fixture(self.assets)
        self.compose = module('compose-runtime')
        self.check = module('linux-assets')

    def rejected(self):
        with self.assertRaises((ValueError, OSError)):
            self.check.verify_assets(self.assets)

    def test_actual_composer_copies_six_and_zip_round_trip(self):
        expanded = self.root / 'expanded'
        composer = self.compose.Composer(expanded / 'files')
        receipt = self.compose.compose_linux_assets(composer, self.assets)
        self.assertEqual(receipt['manifestSha256'], sha((self.assets / NAMES[0]).read_bytes()))
        self.assertEqual(set(composer.payload), {PREFIX + name for name in NAMES})
        self.assertEqual(len(composer.inputs), 6)
        rows = sorted(composer.payload.values(), key=lambda row: row['path'])
        (expanded / 'manifest.json').write_bytes(self.compose.json_bytes({'files': rows}))
        archive_path = self.root / 'runtime.zip'
        self.compose.write_runtime_archive(expanded, archive_path)
        with zipfile.ZipFile(archive_path) as archive:
            for name in NAMES:
                data = archive.read('files/' + PREFIX + name)
                self.assertEqual(data, (self.assets / name).read_bytes())
                self.assertEqual(composer.payload[PREFIX + name]['sha256'], sha(data))
            self.assertEqual(set(archive.namelist()), {'manifest.json'} | {'files/' + PREFIX + name for name in NAMES})

    def test_publish_excludes_raw_intermediates_and_preserves_existing_destination(self):
        (self.assets / 'bootstrap.ext4').write_bytes(b'raw diagnostic image')
        output = self.root / 'published'
        self.check.publish_assets(self.assets, output)
        self.assertEqual(set(p.name for p in output.iterdir()), set(NAMES))
        first = (output / NAMES[0]).read_bytes()
        with self.assertRaises(ValueError):
            self.check.publish_assets(self.assets, output)
        self.assertEqual((output / NAMES[0]).read_bytes(), first)

    def test_missing_or_extra_file(self):
        (self.assets / 'unlisted.txt').write_text('extra')
        self.rejected()
        (self.assets / 'unlisted.txt').unlink()
        (self.assets / 'tools.block').unlink()
        self.rejected()

    def test_symlink_directory_symlink_leaf_hardlink_and_directory_leaf(self):
        original = self.assets / 'bbl64.bin'
        data = original.read_bytes()
        saved = self.root / 'saved'
        saved.write_bytes(data)
        original.unlink()
        original.symlink_to(saved)
        self.rejected()
        original.unlink()
        os.link(saved, original)
        self.rejected()
        original.unlink()
        original.mkdir()
        self.rejected()
        original.rmdir()
        os.mkfifo(original)
        self.rejected()
        original.unlink()
        original.write_bytes(data)
        linked = self.root / 'linked'
        linked.symlink_to(self.assets, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.check.verify_assets(linked)

    def test_paths_and_unknown_fields_are_rejected(self):
        for path in ('../bbl64.bin', '/tmp/bbl64.bin', 'x/bbl64.bin', 'x\\bbl64.bin'):
            with self.subTest(path=path):
                self.manifest['bios']['path'] = path
                write_manifest(self.assets, self.manifest)
                self.rejected()
        self.manifest['bios']['path'] = 'bbl64.bin'
        self.manifest['nativeLibrary'] = '/tmp/attacker.so'
        write_manifest(self.assets, self.manifest)
        self.rejected()

    def test_duplicate_manifest_keys_are_rejected(self):
        raw = (self.assets / NAMES[0]).read_text()
        (self.assets / NAMES[0]).write_text(raw.replace('"bios": {', '"bios": {}, "bios": {'))
        self.rejected()

    def test_fixed_archive_identity_cannot_be_replaced(self):
        self.manifest['archive']['url'] = 'https://example.invalid/base.tar.gz'
        write_manifest(self.assets, self.manifest)
        self.rejected()

    def test_bytes_digest_types_and_gzip_expansion_are_checked(self):
        for key, field, invalid in [('bios', 'bytes', True), ('bios', 'sha256', '0' * 64),
                                     ('bootstrap', 'expandedBytes', 1), ('empty', 'expandedSha256', '0' * 64)]:
            with self.subTest(key=key, field=field):
                previous = self.manifest[key][field]
                self.manifest[key][field] = invalid
                write_manifest(self.assets, self.manifest)
                self.rejected()
                self.manifest[key][field] = previous
        write_manifest(self.assets, self.manifest)
        (self.assets / 'bbl64.bin').write_bytes(b'changed')
        self.rejected()

    def test_invalid_gzip_with_matching_compressed_identity_is_rejected(self):
        data = b'not a gzip image'
        (self.assets / 'empty.ext4.gz').write_bytes(data)
        self.manifest['empty'].update(bytes=len(data), sha256=sha(data))
        write_manifest(self.assets, self.manifest)
        self.rejected()

    def test_copy_cannot_publish_a_different_source_snapshot(self):
        composer = self.compose.Composer(self.root / 'output/files')
        original = composer.add
        def changing_source(source, *args, **kwargs):
            if source.name == 'bbl64.bin':
                source.write_bytes(b'a replacement after initial validation')
            return original(source, *args, **kwargs)
        composer.add = changing_source
        with self.assertRaises(ValueError):
            self.compose.compose_linux_assets(composer, self.assets)

    def test_archive_guard_validates_fixed_set_bytes_and_native_pair(self):
        with zipfile.ZipFile(io.BytesIO(runtime_zip(self.assets))) as archive:
            receipt = self.check.verify_runtime_archive(archive, {'libdsh_linux.so'})
            self.assertEqual(receipt['manifestSha256'], sha((self.assets / NAMES[0]).read_bytes()))
        variants = [runtime_zip(self.assets, omit=('tools.block',)),
                    runtime_zip(self.assets, extra=[('files/' + PREFIX + 'raw.ext4', b'raw')]),
                    runtime_zip(self.assets, extra=[('files/' + PREFIX + 'tools.block', b'duplicate')]),
                    runtime_zip(self.assets, extra=[('files/' + PREFIX + 'tools.block/child', b'child')])]
        for value in variants:
            with self.subTest(size=len(value)), zipfile.ZipFile(io.BytesIO(value)) as archive:
                with self.assertRaises(ValueError):
                    self.check.verify_runtime_archive(archive, {'libdsh_linux.so'})
        bios = (self.assets / 'bbl64.bin').read_bytes()
        (self.assets / 'bbl64.bin').write_bytes(b'X' * len(bios))
        with zipfile.ZipFile(io.BytesIO(runtime_zip(self.assets))) as archive:
            with self.assertRaisesRegex(ValueError, 'SHA256'):
                self.check.verify_runtime_archive(archive, {'libdsh_linux.so'})
        (self.assets / 'bbl64.bin').write_bytes(bios)
        with zipfile.ZipFile(io.BytesIO(runtime_zip(self.assets))) as archive:
            with self.assertRaisesRegex(ValueError, 'require libdsh_linux.so'):
                self.check.verify_runtime_archive(archive, set())
        with zipfile.ZipFile(io.BytesIO(runtime_zip())) as archive:
            self.assertIsNone(self.check.verify_runtime_archive(archive, {'libdsh_linux.so'}))

    def test_root_manifest_accounts_for_all_six_linux_members(self):
        rows = [{'path': PREFIX + name, 'size': (self.assets / name).stat().st_size,
                 'sha256': sha((self.assets / name).read_bytes())} for name in NAMES]
        with zipfile.ZipFile(io.BytesIO(runtime_zip(self.assets, root_manifest={'files': rows}))) as archive:
            self.assertIsNotNone(self.check.verify_runtime_archive(archive, {'libdsh_linux.so'}))
        variants = [
            ('missing root', runtime_zip(self.assets, omit_root=True)),
            ('missing files', runtime_zip(self.assets, root_manifest={})),
            ('omits install manifest', runtime_zip(self.assets, root_manifest={'files': rows[1:]})),
            ('omits asset', runtime_zip(self.assets, root_manifest={'files': rows[:-1]})),
            ('wrong size', runtime_zip(self.assets, root_manifest={'files': [{**rows[0], 'size': rows[0]['size'] + 1}, *rows[1:]]})),
            ('wrong digest', runtime_zip(self.assets, root_manifest={'files': [{**rows[0], 'sha256': '0' * 64}, *rows[1:]]})),
            ('duplicate member', runtime_zip(self.assets, root_manifest={'files': rows + [rows[0]]})),
            ('extra Linux row', runtime_zip(self.assets, root_manifest={'files': rows + [{**rows[0], 'path': PREFIX + 'other.bin'}]})),
        ]
        for label, value in variants:
            with self.subTest(label=label), zipfile.ZipFile(io.BytesIO(value)) as archive:
                with self.assertRaisesRegex(ValueError, 'runtime.*manifest'):
                    self.check.verify_runtime_archive(archive, {'libdsh_linux.so'}, linux_mode='required')
        # Base-only optional ZIPs do not acquire a new Linux validation requirement.
        with zipfile.ZipFile(io.BytesIO(runtime_zip(root_manifest={}))) as archive:
            self.assertIsNone(self.check.verify_runtime_archive(archive, set(), linux_mode='optional'))

    def test_declared_linux_required_rejects_both_missing_and_library_only(self):
        with zipfile.ZipFile(io.BytesIO(runtime_zip())) as archive:
            self.assertIsNone(self.check.verify_runtime_archive(archive, set(), linux_mode='optional'))
            self.assertIsNone(self.check.verify_runtime_archive(archive, {'libdsh_linux.so'}, linux_mode='optional'))
            for libraries in (set(), {'libdsh_linux.so'}):
                with self.assertRaisesRegex(ValueError, 'Linux.*required'):
                    self.check.verify_runtime_archive(archive, libraries, linux_mode='required')
        with zipfile.ZipFile(io.BytesIO(runtime_zip(self.assets))) as archive:
            with self.assertRaisesRegex(ValueError, 'require libdsh_linux.so'):
                self.check.verify_runtime_archive(archive, set(), linux_mode='required')
            self.assertEqual(self.check.verify_runtime_archive(archive, {'libdsh_linux.so'}, linux_mode='required')['manifestSha256'],
                             sha((self.assets / NAMES[0]).read_bytes()))

    def test_final_hap_uses_actual_packaged_bytes_not_input_claims(self):
        for has_assets, has_library in ((False, False), (False, True), (True, False), (True, True)):
            with self.subTest(assets=has_assets, native=has_library):
                output = io.BytesIO()
                with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_STORED) as hap:
                    hap.writestr('resources/rawfile/dsh-runtime/runtime.zip', runtime_zip(self.assets if has_assets else None))
                    if has_library:
                        hap.writestr('libs/arm64-v8a/libdsh_linux.so', b'pre-SDK native fixture (not ELF)')
                with zipfile.ZipFile(output) as hap:
                    if has_assets and has_library:
                        self.assertEqual(self.check.verify_hap_archive(hap, linux_mode='required')['manifestSha256'],
                                         sha((self.assets / NAMES[0]).read_bytes()))
                    else:
                        with self.assertRaises(ValueError):
                            self.check.verify_hap_archive(hap, linux_mode='required')
                    if not has_assets:
                        self.assertIsNone(self.check.verify_hap_archive(hap, linux_mode='optional'))

    def test_final_hap_rejects_ambiguous_or_empty_native_entry(self):
        for flaw in ('duplicate-runtime', 'duplicate-native', 'empty-native'):
            with self.subTest(flaw=flaw), warnings.catch_warnings():
                warnings.simplefilter('ignore', UserWarning)
                output = io.BytesIO()
                with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_STORED) as hap:
                    payload = runtime_zip(self.assets)
                    runtime_name = 'resources/rawfile/dsh-runtime/runtime.zip'
                    library_name = 'libs/arm64-v8a/libdsh_linux.so'
                    hap.writestr(runtime_name, payload)
                    hap.writestr(library_name, b'' if flaw == 'empty-native' else b'fixture')
                    if flaw == 'duplicate-runtime':
                        hap.writestr(runtime_name, payload)
                    if flaw == 'duplicate-native':
                        hap.writestr(library_name, b'fixture')
                with zipfile.ZipFile(output) as hap, self.assertRaises(ValueError):
                    self.check.verify_hap_archive(hap, linux_mode='required')


class HapStagingTests(unittest.TestCase):
    def stage(self, *, assets=True, native=True, linux_mode=None, finish=None, stale=False, replaced=False):
        with tempfile.TemporaryDirectory(prefix='linux-hap-assets-') as temporary:
            root = Path(temporary)
            app = root / 'app'
            helpers = root / 'tooling/ohos'
            helpers.mkdir(parents=True)
            (app / 'ohos/entry/src/main').mkdir(parents=True)
            (app / 'pubspec.lock').write_text('original lock\n')
            module_text = json.dumps({'module': {'abilities': [{'name': 'EntryAbility'}], 'requestPermissions': []}})
            (app / 'ohos/entry/src/main/module.json5').write_text(module_text)
            (app / 'ohos/build-profile.json5').write_text('{"app":{"signingConfigs":[]}}')
            for name in ['build-hap.sh', 'hap-distribution.py']:
                shutil.copy2(ROOT / 'tooling/ohos' / name, helpers / name)
            checker = ROOT / 'runtime/ohos/package/linux-assets.py'
            if checker.exists():
                destination = root / 'runtime/ohos/package'
                destination.mkdir(parents=True)
                shutil.copy2(checker, destination / checker.name)
            observed = root / 'sdk-handoff'
            (helpers / 'patch_framework.py').write_text('from pathlib import Path\nPath(' + repr(str(observed)) + ').write_text("reached")\nraise SystemExit(73)\n')
            libs = root / 'libs'
            libs.mkdir()
            for name in ['libnode.so', 'libdsh_flock.so', 'libdsh_require_builtin.so'] + (['libdsh_linux.so'] if native else []):
                (libs / name).write_bytes(b'explicit pre-SDK placeholder')
            staged = app / 'ohos/entry/libs/arm64-v8a'
            old_staging = {'libdsh_linux.so': b'stale old Linux library', 'libforeign.so': b'preserve unrelated file',
                           'libnode.so': b'preserve old node'} if stale else {}
            if stale:
                staged.mkdir(parents=True)
                for name, data in old_staging.items():
                    (staged / name).write_bytes(data)
            if replaced:
                # Model a staging directory that is no longer the one this
                # invocation created when its failure trap executes.
                (helpers / 'patch_framework.py').write_text(
                    'from pathlib import Path\n'
                    'p=Path("ohos/entry/libs/arm64-v8a")\n'
                    'p.rename(p.with_name("owned-but-moved"))\n'
                    'p.mkdir()\n'
                    '(p / "unrelated.txt").write_text("must survive")\n'
                    'raise SystemExit(73)\n')
            flutter = root / 'flutter/bin/flutter'
            flutter.parent.mkdir(parents=True)
            flutter.write_text('#!/bin/sh\nexit 0\n')
            flutter.chmod(0o755)
            source_assets = root / 'assets'
            fixture(source_assets)
            transport = root / 'transport.zip'
            with zipfile.ZipFile(transport, 'w', compression=zipfile.ZIP_STORED) as archive:
                archive.writestr('dsh-runtime/runtime.zip', runtime_zip(source_assets if assets else None))
            if finish:
                # Exercise the real post-build gate. The fake Flutter command
                # only writes a small ZIP, not a compilable/real device HAP.
                (helpers / 'patch_framework.py').write_text('from pathlib import Path\nPath(' + repr(str(observed)) + ').write_text("reached")\n')
                for name in ('vendor_platform_switches.py', 'prepare-forks.py'):
                    (helpers / name).write_text('pass\n')
                (app / 'ohos/pubspec_overrides.ohos.yaml').write_text('')
                final_payload = root / 'final-runtime.zip'
                final_payload.write_bytes(runtime_zip(source_assets if assets and finish not in ('drop-assets', 'drop-both') else None))
                flutter.write_text('#!/usr/bin/env python3\n'
                    'from pathlib import Path\nimport sys, zipfile\n'
                    'if sys.argv[1:2] == ["build"]:\n'
                    '    hap = Path("ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")\n'
                    '    hap.parent.mkdir(parents=True, exist_ok=True)\n'
                    '    with zipfile.ZipFile(hap, "w", compression=zipfile.ZIP_STORED) as archive:\n'
                    '        archive.write(' + repr(str(final_payload)) + ', "resources/rawfile/dsh-runtime/runtime.zip")\n'
                    + ('        for lib in Path("ohos/entry/libs/arm64-v8a").iterdir():\n'
                       '            archive.write(lib, "libs/arm64-v8a/" + lib.name)\n'
                       if finish == 'from-stage' else
                       '        archive.writestr("libs/arm64-v8a/libdsh_linux.so", b"packaging fixture")\n'
                       if native and finish not in ('drop-native', 'drop-both') else '        pass\n'))
            env = {**os.environ, 'FLUTTER_OHOS': str(flutter), 'DSH_OHOS_NATIVE_LIBS': str(libs),
                   'DSH_NODE_HEADERS': str(root), 'DSH_OHOS_RUNTIME': str(transport)}
            args = ['bash', str(helpers / 'build-hap.sh'), '--debug']
            if linux_mode is not None:
                args += ['--linux-mode', linux_mode]
            result = subprocess.run(args, env=env,
                                    capture_output=True, text=True, timeout=30)
            self.assertFalse((app / 'ohos/entry/src/main/resources/rawfile/dsh-runtime').exists())
            if replaced:
                self.assertEqual({p.name: p.read_bytes() for p in staged.iterdir()}, {'unrelated.txt': b'must survive'})
                backups = list(app.glob('.dsh-native-stage-keep.*/original'))
                self.assertEqual(len(backups), 1)
                self.assertEqual({p.name: p.read_bytes() for p in backups[0].iterdir()}, old_staging)
                self.assertIn('Refusing to remove', result.stderr)
                self.assertIn('original kept at', result.stderr)
            elif stale:
                if finish == 'from-stage':
                    hap = app / 'ohos/entry/build/default/outputs/default/entry-default-unsigned.hap'
                    with zipfile.ZipFile(hap) as output:
                        self.assertEqual({n for n in output.namelist() if n.startswith('libs/arm64-v8a/')},
                                         {'libs/arm64-v8a/' + n for n in ('libnode.so', 'libdsh_flock.so', 'libdsh_require_builtin.so')})
                        self.assertEqual(output.read('libs/arm64-v8a/libnode.so'), b'explicit pre-SDK placeholder')
                self.assertEqual({p.name: p.read_bytes() for p in staged.iterdir()}, old_staging)
            else:
                self.assertFalse((staged / 'libdsh_linux.so').exists())
            self.assertEqual((app / 'pubspec.lock').read_text(), 'original lock\n')
            self.assertEqual((app / 'ohos/entry/src/main/module.json5').read_text(), module_text)
            return result, observed.exists()

    def test_assets_require_native_library(self):
        result, reached = self.stage(assets=True, native=False)
        self.assertFalse(reached, result.stderr)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('require libdsh_linux.so', result.stderr)

    def test_complete_assets_reach_sdk_handoff(self):
        result, reached = self.stage(assets=True, native=True)
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 73)

    def test_library_only_keeps_component_staging_compatible(self):
        result, reached = self.stage(assets=False, native=True)
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 73)

    def test_declared_optional_allows_base_hap(self):
        result, reached = self.stage(assets=False, native=False, linux_mode='optional')
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 73)

    def test_declared_required_rejects_absent_before_sdk(self):
        for native in (False, True):
            with self.subTest(native=native):
                result, reached = self.stage(assets=False, native=native, linux_mode='required')
                self.assertFalse(reached, result.stderr)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('Linux', result.stderr)
                self.assertIn('required', result.stderr)

    def test_declared_required_complete_pair_reaches_sdk(self):
        result, reached = self.stage(assets=True, native=True, linux_mode='required')
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 73)

    def test_required_build_rechecks_fresh_hap_after_packaging(self):
        for finish in ('complete', 'drop-assets', 'drop-native', 'drop-both'):
            with self.subTest(finish=finish):
                result, reached = self.stage(assets=True, native=True, linux_mode='required', finish=finish)
                self.assertTrue(reached, result.stderr)
                if finish == 'complete':
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('"linuxAvailable": true', result.stdout)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Linux assets validation failed', result.stderr)

    def test_optional_complete_input_cannot_lose_linux_in_output(self):
        for finish in ('complete', 'drop-assets', 'drop-native', 'drop-both'):
            with self.subTest(finish=finish):
                result, reached = self.stage(assets=True, native=True, linux_mode='optional', finish=finish)
                self.assertTrue(reached, result.stderr)
                if finish == 'complete':
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Linux assets validation failed', result.stderr)

    def test_default_build_cannot_silently_drop_an_actual_linux_input(self):
        # No new CLI option here: the previous build entry really accepted
        # an incomplete final ZIP even when its staging inputs were complete.
        for finish in ('drop-assets', 'drop-native', 'drop-both'):
            with self.subTest(finish=finish):
                result, reached = self.stage(assets=True, native=True, finish=finish)
                self.assertTrue(reached, result.stderr)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('Linux assets validation failed', result.stderr)

    def test_preexisting_staged_native_files_do_not_leak_into_current_hap(self):
        result, reached = self.stage(assets=False, native=False, linux_mode='optional', finish='from-stage', stale=True)
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_preexisting_staged_native_files_survive_failed_build(self):
        result, reached = self.stage(assets=False, native=False, linux_mode='optional', stale=True)
        self.assertTrue(reached, result.stderr)
        self.assertEqual(result.returncode, 73, result.stderr)

    def test_restore_does_not_remove_a_replaced_native_staging_directory(self):
        result, _ = self.stage(assets=False, native=False, linux_mode='optional', stale=True, replaced=True)
        self.assertNotEqual(result.returncode, 0)

    def test_optional_base_and_library_only_can_build_final_hap(self):
        for native in (False, True):
            with self.subTest(native=native):
                result, reached = self.stage(assets=False, native=native, linux_mode='optional', finish='complete')
                self.assertTrue(reached, result.stderr)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('"linuxAvailable": false', result.stdout)


class RunnerModeTests(unittest.TestCase):
    def test_private_template_requires_verified_final_hap_before_upload(self):
        template = (ROOT / 'tooling/ohos/ci/harmony-hap.yml').read_text()
        match = re.search(r'      - name: Compose the runtime and build the unsigned sideload HAP\n.*?'
                          r'        run: \|\n((?:          [^\n]*\n)+)', template, re.S)
        self.assertIsNotNone(match)
        # Execute precisely the trusted template run block with a synthetic
        # producer, no actual private repository, network, SDK or release.
        run = '\n'.join(line[10:] for line in match[1].splitlines())
        for mode in ('legacy', 'legacy-permissive', 'missing', 'complete'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                scripts = root / 'tooling/ohos/ci'; scripts.mkdir(parents=True)
                checks = root / 'runtime/ohos/package'; checks.mkdir(parents=True)
                assets = root / 'fixtures'; fixture(assets)
                source = root / 'input.hap'
                complete = mode == 'complete'
                with zipfile.ZipFile(source, 'w', compression=zipfile.ZIP_STORED) as hap:
                    hap.writestr('resources/rawfile/dsh-runtime/runtime.zip', runtime_zip(assets if complete else None))
                    if complete:
                        hap.writestr('libs/arm64-v8a/libdsh_linux.so', b'synthetic native file')
                (scripts / 'package-hap.sh').write_text('cp ' + str(source) + ' "$2"\n')
                checker = checks / 'linux-assets.py'
                if mode == 'legacy':
                    checker.write_text('import argparse\np=argparse.ArgumentParser(); p.add_argument("--hap"); p.parse_args()\nprint("null")\n')
                elif mode == 'legacy-permissive':
                    checker.write_text('print("null")\n')
                else:
                    shutil.copy2(ROOT / 'runtime/ohos/package/linux-assets.py', checker)
                output = root / 'github-output'
                env = {**os.environ, 'AOT_PATH': str(root / 'unused'), 'RUNNER_TEMP': str(root),
                       'GITHUB_RUN_ID': 'fixture', 'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_OUTPUT': str(output)}
                result = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', run], cwd=root, env=env,
                                        capture_output=True, text=True, timeout=20)
                if complete:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('hap=', output.read_text())
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertFalse(output.exists(), 'an unverified HAP may not be handed to upload-artifact')

    def test_public_ci_entry_gates_required_before_dependency_install(self):
        for mode, assets, native, reaches in [('optional', False, False, True),
                                              ('optional', True, False, False),
                                              ('required', False, False, False),
                                              ('required', True, False, False),
                                              ('required', False, True, False),
                                              ('required', True, True, True)]:
            with self.subTest(mode=mode, assets=assets, native=native), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                script = root / 'tooling/ohos/ci/package-hap.sh'
                script.parent.mkdir(parents=True)
                shutil.copy2(ROOT / 'tooling/ohos/ci/package-hap.sh', script)
                composition = root / 'runtime/ohos/package/composition.json'
                composition.parent.mkdir(parents=True)
                composition.write_text('{"installation":{"npmVersion":"fixture"}}')
                libs = root / 'libs'; libs.mkdir()
                (libs / 'libdsh_image_codec.so').write_bytes(b'fixture')
                if native: (libs / 'libdsh_linux.so').write_bytes(b'fixture')
                sdk = root / 'sdk'; sdk.mkdir()
                aot = root / 'aot'; aot.mkdir()
                asset_path = root / 'assets'
                if assets: fixture(asset_path)
                marker = root / 'npm-reached'
                stubs = root / 'bin'; stubs.mkdir()
                npm = stubs / 'npm'
                npm.write_text('#!/bin/sh\ntouch ' + str(marker) + '\nexit 73\n')
                npm.chmod(0o755)
                env = {**os.environ, 'PATH': str(stubs) + os.pathsep + os.environ['PATH'],
                       'OHOS_SDK': str(sdk), 'DSH_OHOS_NATIVE_LIBS': str(libs),
                       'DSH_NODE_HEADERS': str(root), 'DSH_OHOS_LINUX_MODE': mode,
                       'DSH_OHOS_LINUX_ASSETS': str(asset_path) if assets else ''}
                result = subprocess.run(['bash', str(script), str(aot), str(root / 'out.hap')], env=env,
                                        capture_output=True, text=True, timeout=20)
                self.assertEqual(marker.exists(), reaches, result.stderr)
                if reaches:
                    self.assertEqual(result.returncode, 73)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Linux', result.stderr)

    def test_check_arkts_full_preflight_validates_linux_before_sdk_work(self):
        for mode, assets, reaches in [('optional', False, True), ('required', False, False), ('required', True, True)]:
            with self.subTest(mode=mode, assets=assets), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                helpers = root / 'tooling/ohos'; helpers.mkdir(parents=True)
                shutil.copy2(ROOT / 'tooling/ohos/check-arkts.sh', helpers / 'check-arkts.sh')
                checks = root / 'runtime/ohos/package'; checks.mkdir(parents=True)
                shutil.copy2(ROOT / 'runtime/ohos/package/linux-assets.py', checks / 'linux-assets.py')
                marker = root / 'native-assets-reached'
                (helpers / 'native_assets.py').write_text('from pathlib import Path\nPath(' + repr(str(marker)) + ').touch()\nraise SystemExit(73)\n')
                sdk = root / 'sdk'
                for name in ('ets', 'js', 'native', 'toolchains'):
                    part = sdk / name; part.mkdir(parents=True)
                    (part / 'oh-uni-package.json').write_text('{"apiVersion":26,"version":"26.0.0.38"}')
                aot = root / 'aot'
                (aot / 'arm64-v8a').mkdir(parents=True); (aot / 'flutter_assets').mkdir()
                (aot / 'arm64-v8a/app.so').touch(); (aot / 'flutter_assets/AssetManifest.bin').touch()
                libs = root / 'native'; libs.mkdir()
                for name in ('libnode.so', 'libdsh_flock.so', 'libdsh_require_builtin.so'):
                    (libs / name).write_bytes(b'fixture')
                if assets: (libs / 'libdsh_linux.so').write_bytes(b'fixture')
                (root / 'node_api.h').touch()
                asset_path = root / 'assets'; fixture(asset_path)
                transport = root / 'transport.zip'
                with zipfile.ZipFile(transport, 'w', compression=zipfile.ZIP_STORED) as archive:
                    archive.writestr('dsh-runtime/runtime.zip', runtime_zip(asset_path if assets else None))
                source = root / 'app/ohos'; source.mkdir(parents=True)
                stubs = root / 'bin'; stubs.mkdir()
                for name in ('node', 'java'):
                    tool = stubs / name; tool.write_text('#!/bin/sh\nexit 77\n'); tool.chmod(0o755)
                env = {**os.environ, 'PATH': str(stubs) + os.pathsep + os.environ['PATH'],
                       'NODE': str(stubs / 'node'), 'JAVA_HOME': ''}
                result = subprocess.run(['bash', str(helpers / 'check-arkts.sh'), '--sdk', str(sdk),
                    '--source', str(source), '--work', str(root / 'work'), '--full',
                    '--aot', str(aot), '--native', str(libs), '--runtime', str(transport),
                    '--node-headers', str(root), '--linux-mode', mode], env=env, capture_output=True, text=True, timeout=20)
                self.assertEqual(marker.exists(), reaches, result.stderr)
                self.assertNotEqual(result.returncode, 0)
                if not reaches: self.assertIn('Linux assets are required', result.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
