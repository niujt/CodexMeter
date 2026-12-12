"""Offline release orchestration tests. No production keys, uploads or Git writes."""
from contextlib import ExitStack
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release_macos as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.addCleanup(os.chdir, Path.cwd())
        self.root = Path(tempfile.mkdtemp(prefix='codex-health-release-test-'))
        self.feed = self.root / 'appcast.xml'
        self.feed.write_text('original')
        self.dmg = self.root / 'CodexMeter-2.0.0-macos.dmg'
        self.dmg.write_bytes(b'package')
        self.checksum = Path(str(self.dmg) + '.sha256')
        self.checksum.write_text(release.digest(self.dmg))
        assets = [dict(name=p.name, state='uploaded', digest='sha256:' + release.digest(p))
                  for p in [self.dmg, self.checksum]]
        self.draft = dict(id=15, html_url='mock', draft=True, prerelease=False, assets=assets)
        self.public = dict(self.draft, draft=False)
        stack.enter_context(patch.dict(os.environ, SPARKLE_PRIVATE_KEY=''))
        stack.enter_context(patch.object(release, 'ROOT', self.root))
        stack.enter_context(patch.object(release, 'FEED_PATH', self.feed))
        stack.enter_context(patch.object(release.tempfile, 'mkdtemp', return_value=str(self.root)))
        stack.enter_context(patch.object(release.time, 'sleep'))
        stack.enter_context(patch.object(release.subprocess, 'check_output', return_value=b'signed'))
        for name in ('run', 'read', 'source', 'remote_sha', 'versions', 'build_package',
                     'keychain_ready', 'releases', 'download', 'sign'):
            setattr(self, name, stack.enter_context(patch.object(release, name)))
        self.versions.return_value = ('2.0.0', 100)
        self.source.return_value = 'abc'
        self.remote_sha.side_effect = ['', '', 'abc', 'abc']
        self.releases.side_effect = [[], [], [self.draft], [self.draft], [self.public], [self.public]]
        self.read.return_value = 'new'
        signed = self.root / 'signed.xml'
        signed.write_text('signed')
        self.sign.return_value = signed

    def execute(self, *args):
        with patch('sys.argv', ['release_macos.py', *args]):
            release.main()

    def test_draft_then_resume(self):
        self.execute('--draft-only')
        self.assertEqual(self.feed.read_text(), 'original')
        self.download.assert_not_called()
        self.sign.assert_not_called()
        self.assertIn('--draft', self.run.call_args.args)
        self.assertIn(self.dmg, self.run.call_args.args)
        self.assertIn(self.checksum, self.run.call_args.args)
        self.execute('--resume', str(self.root))
        self.build_package.assert_called_once()
        self.download.assert_called_once()
        self.sign.assert_called_once()
        self.assertEqual(self.feed.read_text(), 'signed')
        self.assertEqual(self.run.call_args.args[:2], ('git', 'push'))
        self.assertFalse(any('publish' in c.args for c in self.run.call_args_list))

    def test_download_failure_preserves_feed(self):
        self.download.side_effect = SystemExit('bad digest')
        with self.assertRaisesRegex(SystemExit, 'bad digest'):
            self.execute()
        self.sign.assert_not_called()
        self.assertEqual(self.feed.read_text(), 'original')

    def test_replaced_asset_blocks_download(self):
        self.public['assets'] = []
        with self.assertRaisesRegex(SystemExit, '上传不完整'):
            self.execute()
        self.download.assert_not_called()

    def test_missing_key_leaves_resumable_draft(self):
        self.keychain_ready.return_value = False
        with self.assertRaisesRegex(SystemExit, 'Sparkle'):
            self.execute()
        self.assertTrue((self.root / 'draft.json').is_file())
        self.assertEqual(self.feed.read_text(), 'original')

    def test_duplicate_stops_before_build(self):
        self.releases.side_effect = [[self.draft]]
        with self.assertRaisesRegex(SystemExit, '同名'):
            self.execute()
        self.build_package.assert_not_called()

    def test_wrong_tag_stops_before_download(self):
        self.remote_sha.side_effect = ['', '', 'other']
        with self.assertRaisesRegex(SystemExit, '标签'):
            self.execute()
        self.download.assert_not_called()

    def test_prerelease_stops_before_download(self):
        self.public['prerelease'] = True
        with self.assertRaisesRegex(SystemExit, '预发布'):
            self.execute()
        self.download.assert_not_called()


if __name__ == '__main__':
    unittest.main()
