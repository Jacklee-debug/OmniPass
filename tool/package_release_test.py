import concurrent.futures
from io import BytesIO
from pathlib import Path
import plistlib
import runpy
import shutil
import stat
import struct
import tempfile
import unittest
import zipfile


release_tool = runpy.run_path(str(Path(__file__).with_name("package-release.py")))
publish = release_tool["publish"]
APK_NAME = "omnipass-1.0.0-build62-arm64-v8a.apk"
MAC_NAME = "OmniPass-1.0.0-build62-macos.zip"
PLIST_PATH = "omnipass.app/Contents/Info.plist"
RELEASE_CERT = "004d525682253fa50abcb3906b39ac6b2e026f8789a7888655bc967a0ea626c6"


class PackageReleaseTest(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        root = Path(area.name)
        self.root = root
        self.releases = root / "releases"
        self.aapt = root / "aapt"
        self.aapt.write_text('#!/bin/sh\nhead -n 2 "$3"\n', encoding="utf-8")
        self.aapt.chmod(0o700)
        apksigner = root / "apksigner"
        apksigner.write_text(
            '#!/bin/sh\n'
            'cert=' + RELEASE_CERT + '\n'
            'case "$(tail -n 1 "$4")" in\n'
            '  foreign) cert=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ;;\n'
            '  unsigned) exit 1 ;;\n'
            'esac\n'
            'echo "Signer #1 certificate SHA-256 digest: $cert"\n'
            'echo "Verified using v2 scheme (APK Signature Scheme v2): true"\n'
            'echo "Verified using v3 scheme (APK Signature Scheme v3): true"\n',
            encoding="utf-8",
        )
        apksigner.chmod(0o700)
        self.codesign = root / "codesign"
        self.codesign.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        self.codesign.chmod(0o700)

    def stage(self, name, content="original"):
        directory = self.root / name
        directory.mkdir()
        for abi, offset in (("armeabi-v7a", 1000), ("arm64-v8a", 2000)):
            path = directory / f"omnipass-1.0.0-build62-{abi}.apk"
            path.write_text(
                f"package: name='com.omnipass.omnipass' versionCode='{offset + 62}' versionName='1.0.0'\n"
                f"native-code: '{abi}'\n"
                f"{content}\n",
                encoding="utf-8",
            )
        with zipfile.ZipFile(directory / MAC_NAME, "w") as archive:
            archive.writestr(
                PLIST_PATH,
                plistlib.dumps({
                    "CFBundleIdentifier": "com.omnipass.omnipass",
                    "CFBundleExecutable": "omnipass",
                    "CFBundleShortVersionString": "1.0.0",
                    "CFBundleVersion": "62",
                }),
            )
            runner = zipfile.ZipInfo("omnipass.app/Contents/MacOS/omnipass")
            runner.external_attr = (stat.S_IFREG | 0o755) << 16
            archive.writestr(runner, "test substitute for a signed executable")
        (directory / "BUILD-INFO.txt").write_text("fixture", encoding="utf-8")
        (directory / "内测说明.md").write_text("fixture", encoding="utf-8")
        return directory

    def deliver(self, stage):
        return publish(
            stage, self.releases, "1.0.0", 62, str(self.aapt), codesign=str(self.codesign),
        )

    def assert_not_published(self):
        self.assertFalse((self.releases / "v1.0.0-build62").exists())
        self.assertFalse((self.releases / ".published-builds" / "62.sha256").exists())

    def test_same_binary_replays_and_different_binary_is_rejected(self):
        stage = self.stage("first")
        destination = self.deliver(stage)
        manifest = (destination / "SHA256SUMS").read_bytes()
        self.assertEqual(self.deliver(stage), destination)
        with self.assertRaisesRegex(ValueError, "产物不同"):
            self.deliver(self.stage("second", content="changed"))
        self.assertEqual((destination / "SHA256SUMS").read_bytes(), manifest)
        self.assertEqual(len(list(self.releases.glob("v*"))), 1)

    def test_accepts_newer_apksigner_signer_line_format(self):
        """build-tools 37 起 apksigner 输出 "V3.0 Signer:"，必须同样被接受。"""
        apksigner = self.root / "apksigner"
        apksigner.write_text(
            '#!/bin/sh\n'
            'echo "V3.0 Signer: certificate SHA-256 digest: ' + RELEASE_CERT + '"\n'
            'echo "Verified using v2 scheme (APK Signature Scheme v2): true"\n'
            'echo "Verified using v3 scheme (APK Signature Scheme v3): true"\n',
            encoding="utf-8",
        )
        apksigner.chmod(0o700)

        destination = self.deliver(self.stage("v3-format"))

        self.assertTrue((destination / "SHA256SUMS").is_file())

    def test_rejects_old_android_version_even_if_filename_matches(self):
        stage = self.stage("wrong-version")
        apk = stage / APK_NAME
        apk.write_text(apk.read_text(encoding="utf-8").replace("2062", "2061"), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "包名或版本不匹配"):
            self.deliver(stage)
        self.assert_not_published()

    def test_foreign_certificate_and_failed_signature_leave_no_receipt(self):
        for content, error in (("foreign", "签名证书"), ("unsigned", "签名校验失败")):
            with self.subTest(content=content):
                stage = self.stage(content)
                with (stage / APK_NAME).open("a", encoding="utf-8") as apk:
                    apk.write(content + "\n")
                with self.assertRaisesRegex(ValueError, error):
                    self.deliver(stage)
                self.assert_not_published()

    def test_plist_only_zip_leaves_no_receipt(self):
        stage = self.stage("plist-only")
        path = stage / MAC_NAME
        with zipfile.ZipFile(path) as archive:
            plist = archive.read(PLIST_PATH)
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr(PLIST_PATH, plist)
        with self.assertRaisesRegex(ValueError, "缺少应用清单或可执行文件"):
            self.deliver(stage)
        self.assert_not_published()

    def test_macos_signing_failure_leaves_no_receipt(self):
        stage = self.stage("bad-mac-signature")
        self.codesign.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "macOS 应用签名或完整性"):
            self.deliver(stage)
        self.assert_not_published()

    def test_archive_path_and_symlink_cannot_escape(self):
        stage = self.stage("traversal")
        with zipfile.ZipFile(stage / MAC_NAME, "a") as archive:
            archive.writestr("omnipass.app/../../outside", "unexpected")
        with self.assertRaisesRegex(ValueError, "无效路径"):
            self.deliver(stage)
        self.assert_not_published()

        stage = self.stage("symlink")
        with zipfile.ZipFile(stage / MAC_NAME, "a") as archive:
            link = zipfile.ZipInfo("omnipass.app/Contents/link")
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, "../..")
        with self.assertRaisesRegex(ValueError, "越界的符号链接"):
            self.deliver(stage)
        self.assert_not_published()

        stage = self.stage("long-symlink")
        with zipfile.ZipFile(stage / MAC_NAME, "a") as archive:
            link = zipfile.ZipInfo("omnipass.app/Contents/long")
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, "兑" * 1400)
        with self.assertRaisesRegex(ValueError, "无效符号链接"):
            self.deliver(stage)
        self.assert_not_published()

        stage = self.stage("chained-symlink")
        with zipfile.ZipFile(stage / MAC_NAME, "a") as archive:
            for name, target in (("alias", "../help"), ("bad", "alias/../..")):
                link = zipfile.ZipInfo(f"omnipass.app/Contents/{name}")
                link.external_attr = (stat.S_IFLNK | 0o777) << 16
                archive.writestr(link, target)
        with self.assertRaisesRegex(ValueError, "越界的符号链接"):
            self.deliver(stage)
        self.assert_not_published()

    def test_rejects_unlisted_records_and_inconsistent_local_headers(self):
        for variant in ("unlisted", "header", "trailing", "duplicate-offset"):
            with self.subTest(variant=variant):
                stage = self.stage(variant)
                path = stage / MAC_NAME
                payload = bytearray(path.read_bytes())
                if variant == "unlisted":
                    unseen = BytesIO()
                    with zipfile.ZipFile(unseen, "w") as extra:
                        extra.writestr("unsigned-extra.txt", "test marker")
                    hidden = unseen.getvalue().split(b"PK\x01\x02", 1)[0]
                    end = payload.rindex(b"PK\x05\x06")
                    directory = struct.unpack_from("<I", payload, end + 16)[0]
                    struct.pack_into("<I", payload, end + 16, directory + len(hidden))
                    payload[directory:directory] = hidden
                elif variant == "header":
                    struct.pack_into("<H", payload, 8, zipfile.ZIP_DEFLATED)
                elif variant == "duplicate-offset":
                    end = payload.rindex(b"PK\x05\x06")
                    directory = struct.unpack_from("<I", payload, end + 16)[0]
                    second = payload.index(b"PK\x01\x02", directory + 4, end)
                    struct.pack_into("<I", payload, second + 42, 0)
                else:
                    payload.extend(b"other data")
                path.write_bytes(payload)
                with self.assertRaisesRegex(ValueError, "本地记录与中央目录不一致"):
                    self.deliver(stage)
                self.assert_not_published()

    def test_deflate_length_cannot_disguise_extra_bytes(self):
        stage = self.stage("payload-padding")
        path = stage / MAC_NAME
        memory = BytesIO()
        with zipfile.ZipFile(path) as valid, zipfile.ZipFile(memory, "w") as changed:
            for entry in valid.infolist():
                changed.writestr(entry, valid.read(entry), compress_type=zipfile.ZIP_DEFLATED)
        data = bytearray(memory.getvalue())
        end = data.rindex(b"PK\x05\x06")
        directory = struct.unpack_from("<I", data, end + 16)[0]
        central = data.rindex(b"PK\x01\x02", directory, end)
        local = struct.unpack_from("<I", data, central + 42)[0]
        packed = struct.unpack_from("<I", data, central + 20)[0]
        padding = b"hidden data within the advertised compressed span"
        struct.pack_into("<I", data, central + 20, packed + len(padding))
        struct.pack_into("<I", data, local + 18, packed + len(padding))
        struct.pack_into("<I", data, end + 16, directory + len(padding))
        data[directory:directory] = padding
        path.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "数据长度或校验值不一致"):
            self.deliver(stage)
        self.assert_not_published()

    def test_extra_extracted_file_or_changed_link_is_rejected(self):
        tree = self.root / "extracted"
        bundle = tree / "omnipass.app"
        bundle.mkdir(parents=True)
        runner = bundle / "binary"
        runner.write_bytes(b"fixture")
        link = bundle / "alias"
        link.symlink_to("binary")
        expected = {
            ("omnipass.app",): stat.S_IFDIR,
            ("omnipass.app", "binary"): stat.S_IFREG,
            ("omnipass.app", "alias"): stat.S_IFLNK,
        }
        links = {("omnipass.app", "alias"): ["binary"]}
        verify = release_tool["_verify_extracted_macos_tree"]
        verify(tree, expected, links)
        with self.assertRaisesRegex(ValueError, "符号链接与 ZIP 目录不一致"):
            verify(tree, expected, {("omnipass.app", "alias"): ["elsewhere"]})
        (tree / "extra.txt").write_bytes(b"fixture")
        with self.assertRaisesRegex(ValueError, "解包结果与 ZIP 目录不一致"):
            verify(tree, expected, links)

    def test_personal_path_split_across_chunks_in_native_data(self):
        from artifact_guard import check_artifact

        sample = self.root / 'synthetic.apk'
        for prefix in ('/Users', '/home', 'C:/Users'):
            with self.subTest(prefix=prefix):
                with zipfile.ZipFile(sample, 'w', zipfile.ZIP_DEFLATED) as archive:
                    archive.writestr('lib/sample.so', b'x' * (2**20 - 4) +
                                     (prefix + '/private-fixture/objects').encode())
                with self.assertRaisesRegex(ValueError, '个人构建路径'):
                    check_artifact(sample)

    def test_sdk_example_does_not_mask_another_path_in_the_same_file(self):
        import io
        from artifact_guard import inspect

        # Unix URI example in dart:core uri.dart:64.
        example = b"/home/myself/images/image.png', windows: false);\\n"
        inspect('lib/arm64-v8a/libflutter.so', io.BytesIO(example))
        with self.assertRaises(ValueError):
            inspect('notes.txt', io.BytesIO(example))
        with self.assertRaises(ValueError):
            inspect('libflutter.so', io.BytesIO(example + b'/home/private-fixture/work/'))
        with self.assertRaises(ValueError):
            inspect('libflutter.so', io.BytesIO(example.replace(b'image.png', b'other.png')))

    def test_private_paths_in_zip_and_release_notes_block_delivery(self):
        for location in ('zip', 'notes', 'apk'):
            stage = self.stage('private-' + location)
            marker = '/' + 'Users/' + 'private-fixture/.pub-cache/hosted'
            if location == 'zip':
                with zipfile.ZipFile(stage / MAC_NAME, 'a') as archive:
                    archive.writestr('omnipass.app/Contents/Resources/demo', marker)
            elif location == 'notes':
                (stage / '内测说明.md').write_text(marker)
            else:
                with next(stage.glob('*.apk')).open('a') as f:
                    f.write(marker)
            with self.assertRaisesRegex(ValueError, '个人构建路径') as error:
                self.deliver(stage)
            self.assertNotIn('private-fixture', str(error.exception))
            self.assert_not_published()

    def test_rejects_an_altered_existing_manifest(self):
        stage = self.stage("first")
        destination = self.deliver(stage)
        (destination / "SHA256SUMS").write_text("tampered", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "与校验清单不一致"):
            self.deliver(stage)

    def test_binding_survives_cleanup_of_delivered_directory(self):
        original = self.stage("first")
        destination = self.deliver(original)
        shutil.rmtree(destination)
        with self.assertRaisesRegex(ValueError, "产物不同"):
            self.deliver(self.stage("second", content="changed"))
        self.assertFalse(destination.exists())
        self.assertEqual(self.deliver(original), destination)

    def test_concurrent_different_builds_publish_only_one(self):
        first = self.stage("one")
        second = self.stage("two", content="different")
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as workers:
            results = [workers.submit(self.deliver, stage) for stage in (first, second)]
            published = []
            for result in results:
                try:
                    published.append(result.result())
                except ValueError as error:
                    self.assertIn("产物不同", str(error))
        self.assertEqual(len(published), 1)
        self.assertTrue((published[0] / "SHA256SUMS").is_file())


if __name__ == "__main__":
    unittest.main()
