#!/usr/bin/env python3
"""Build locally, stage a draft, then wait for human publication before updating Sparkle."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

from validate_widget_version import validate
from validate_update_config import FEED

ROOT = Path(__file__).resolve().parents[1]
REPO = 'niujt/CodexMeter'
FEED_PATH = Path('updates/macos/appcast.xml')
NOTES = Path('updates/macos/release-notes.txt')
BIN = Path('output/macos/source-packages/artifacts/sparkle/Sparkle/bin')
EMAIL = '670482466@qq.com'
NS = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def read(*args):
    return subprocess.check_output(args, text=True).strip()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def versions():
    app, widget = [plistlib.loads(Path('Resources', name).read_bytes())
                   for name in ('Info.plist', 'WidgetInfo.plist')]
    errors = validate(app, widget)
    require(not errors, '\n'.join(errors))
    version, build = app['CFBundleShortVersionString'], int(app['CFBundleVersion'])
    notes = NOTES.read_text().strip()
    require(0 < len(notes) <= 10000, '请填写 macOS 发布说明。')
    for item in ET.parse(FEED_PATH).findall('./channel/item'):
        old = item.findtext(NS + 'shortVersionString')
        require(tuple(map(int, version.split('.'))) > tuple(map(int, old.split('.')))
                and build > int(item.findtext(NS + 'version')),
                f'{version} ({build}) 已发布或版本回退，请同时递增版本号和构建号。')
        require(notes != item.findtext('description', '').strip(), '请更新发布说明。')
    return version, build


def remote_sha(ref):
    result = read('git', 'ls-remote', 'origin', ref)
    return result.split()[0] if result else ''


def source():
    for flags in ([], ['--push']):
        url = read('git', 'remote', 'get-url', *flags, 'origin')
        require(url in [prefix + REPO + suffix for prefix in ('https://github.com/', 'git@github.com:')
                        for suffix in ('', '.git')], 'origin 与更新源仓库不一致。')
    require(read('git', 'branch', '--show-current') == 'main'
            and not read('git', 'status', '--porcelain', '-uno')
            and not read('git', 'ls-files', '--others', '--exclude-standard', '--',
                         'Sources', 'Resources', 'CodexMeter.xcodeproj', 'script', ':!script/__pycache__'),
            '请先提交 main 上的源码和发布配置。')
    head = read('git', 'rev-parse', 'HEAD')
    require(head == remote_sha('refs/heads/main'), '请先同步本地与远端 main。')
    return head


def releases(tag):
    query = '.[] | select(.tag_name == "' + tag + '") | {id,draft,prerelease,assets,html_url}'
    lines = read('gh', 'api', '--hostname', 'github.com', '--paginate',
                 f'repos/{REPO}/releases?per_page=100', '--jq', query)
    return [json.loads(line) for line in lines.splitlines()]


def check_assets(release, files):
    assets = {a['name']: a for a in release['assets']}
    for path in files:
        asset = assets.get(path.name, {})
        require(asset.get('state') == 'uploaded' and asset.get('digest') == 'sha256:' + digest(path),
                f'上传不完整或文件已更改，请检查 {path.name}。')


def wait_public(tag, release_id, files):
    while True:
        matches = releases(tag)
        require(len(matches) == 1 and matches[0]['id'] == release_id, 'Release 已变化，请检查草稿。')
        release = matches[0]
        check_assets(release, files)
        if not release['draft']:
            require(not release['prerelease'], '预发布版本不更新正式更新源。')
            return
        time.sleep(30)


def download(tag, files, folder):
    for path in files:
        target = folder / path.name
        run('curl', '--proto', '=https', '--fail', '--silent', '--show-error', '--location',
            '--retry', '3', '--max-time', '300', '--output', target,
            f'https://github.com/{REPO}/releases/download/{tag}/{path.name}')
        require(digest(target) == digest(path), f'正式下载文件与本地不一致，停止更新 {path.name}')
    run('shasum', '-a', '256', '-c', files[1].name, cwd=folder)
    run('script/validate_distribution.sh', '--dmg', folder / files[0].name)


def configured_key():
    return re.search(r'^CODEX_HEALTH_UPDATE_PUBLIC_KEY\s*=\s*(\S+)',
                     Path('Resources/Updates.xcconfig').read_text(), re.M).group(1)


def keychain_ready():
    lookup = subprocess.run([BIN / 'generate_keys', '--account', os.getenv('SPARKLE_ACCOUNT', 'ed25519'),
                             '-p'], text=True, capture_output=True)
    return lookup.returncode == 0 and lookup.stdout.strip() == configured_key()


def build_package(folder, version, build):
    env = dict(os.environ, DIST_DIR=str(folder), BUILD_DIR=str(folder / 'build'),
               SOURCE_PACKAGES_DIR=str(ROOT / 'output/macos/source-packages'),
               REQUIRE_APP_UPDATES='1', UPDATE_XCCONFIG=str(ROOT / 'Resources/Updates.xcconfig'),
               CODEX_HEALTH_TEST_CLEANUP='0')
    run('script/test_usage.sh', env=env)
    run('script/build_distribution.sh', env=env)
    validate_bundle(folder, version, build)


def validate_bundle(folder, version, build):
    app = folder / 'Codex Health.app'
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    require((info['CFBundleShortVersionString'], info['CFBundleVersion'], info['SUPublicEDKey'])
            == (version, str(build), configured_key()), '打包版本或更新公钥不匹配。')
    teams = []
    for bundle in (app, app / 'Contents/PlugIns/CodexMeterWidget.appex'):
        details = subprocess.run(['codesign', '-dv', bundle], check=True, text=True, capture_output=True)
        team = re.search(r'^TeamIdentifier=([A-Z0-9]{10})$', details.stderr, re.M)
        require(team, '发布禁止使用临时签名。')
        teams.append(team.group(1))
        meta = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
        for arch in ('arm64', 'x86_64'):
            run('lipo', bundle / 'Contents/MacOS' / meta['CFBundleExecutable'], '-verify_arch', arch)
    require(teams[0] == teams[1], '应用与小组件签名团队不一致。')


def prepare_key(folder, secret):
    if not secret:
        require(keychain_ready(), '未找到匹配的 Sparkle 签名密钥。配置原密钥后用 --resume 继续。')
        return None
    helper = folder / 'public-key'
    run('xcrun', 'swiftc', 'script/sparkle_public_key.swift', '-o', helper)
    public = subprocess.run([helper], input=secret, text=True, capture_output=True)
    require(public.returncode == 0 and public.stdout.strip() == configured_key(),
            'SPARKLE_PRIVATE_KEY 与应用公钥不匹配，请配置原密钥后用 --resume 继续。')
    return helper


def sign(folder, dmg, tag, version, build, secret, expected, helper):
    env = dict(os.environ)
    if secret:
        keys = ['--public-key-tool', helper]
        env['SPARKLE_PRIVATE_KEY'] = secret
    else:
        keys = ['--keychain-account', os.getenv('SPARKLE_ACCOUNT', 'ed25519')]
    run(sys.executable, 'script/export_macos_update_config.py', *keys,
        '--sign-tool', BIN / 'sign_update', '--output', folder / 'signed',
        '--package', dmg, '--expected-sha256', expected, '--release-tag', tag,
        '--version', version, '--build', str(build), '--release-notes', NOTES, env=env)
    return folder / 'signed/appcast.xml'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--draft-only', action='store_true', help='上传草稿后退出')
    mode.add_argument('--resume', type=Path, help='从本地发布目录继续等待及验证')
    args = parser.parse_args()
    secret = os.environ.pop('SPARKLE_PRIVATE_KEY', '')
    os.chdir(ROOT)
    version, build = versions()
    tag = 'macos-v' + version
    head = source()
    run('gh', 'auth', 'status', '--hostname', 'github.com', stdout=subprocess.DEVNULL)
    if args.resume:
        folder = args.resume.resolve()
    else:
        require(not releases(tag) and not remote_sha('refs/tags/' + tag), '同名草稿、Release 或标签已存在。')
        Path('dist').mkdir(exist_ok=True)
        folder = Path(tempfile.mkdtemp(prefix=tag + '.', dir=ROOT / 'dist'))
    dmg = folder / f'CodexMeter-{version}-macos.dmg'
    files = [dmg, Path(str(dmg) + '.sha256')]
    receipt = folder / 'draft.json'
    if not args.resume:
        build_package(folder, version, build)
        require(source() == head and not releases(tag) and not remote_sha('refs/tags/' + tag),
                '构建期间源码或发布状态已变化。')
        run('gh', 'release', 'create', tag, '--repo', 'github.com/' + REPO, '--draft',
            '--target', head, '--title', 'Codex Health ' + version, '--notes-file', NOTES, *files)
        matches = releases(tag)
        require(len(matches) == 1 and matches[0]['draft'], '草稿状态异常。')
        data = dict(id=matches[0]['id'], head=head, tag=tag, sha256=[digest(f) for f in files])
        receipt.write_text(json.dumps(data, indent=2))
        print('请审核草稿并手动发布', matches[0]['html_url'], flush=True)
        print('可随时中断，续跑命令为 python3 script/release_macos.py --resume', shlex.quote(str(folder)), flush=True)
        check_assets(matches[0], files)
        if args.draft_only:
            return
    data = json.loads(receipt.read_text())
    require(data['head'] == head and data['tag'] == tag and data['sha256'] == [digest(f) for f in files],
            '发布记录与源码或安装包不一致。')
    stage = Path(tempfile.mkdtemp(prefix='verify.', dir=folder))
    helper = prepare_key(stage, secret)
    print('等待手动发布，每 30 秒检查一次。', flush=True)
    wait_public(tag, data['id'], files)
    require(remote_sha('refs/tags/' + tag) == head, '正式标签与构建提交不一致。')
    download(tag, files, stage)
    require(source() == head, '源码已变化，停止签名。')
    signed = sign(stage, stage / dmg.name, tag, version, build, secret, data['sha256'][0], helper)
    require(source() == head and remote_sha('refs/tags/' + tag) == head, '发布提交已变化。')
    current = releases(tag)
    require(len(current) == 1 and current[0]['id'] == data['id']
            and not current[0]['draft'] and not current[0]['prerelease'], '正式发布状态已变更。')
    check_assets(current[0], [stage / path.name for path in files])
    FEED_PATH.write_bytes(signed.read_bytes())
    env = dict(os.environ, GIT_AUTHOR_EMAIL=EMAIL, GIT_COMMITTER_EMAIL=EMAIL)
    run('git', 'commit', '--only', '-m', f'Publish signed macOS {version} update feed', '--', FEED_PATH, env=env)
    run('git', 'push', 'origin', 'HEAD:refs/heads/main')
    for _ in range(12):
        live = subprocess.check_output(['curl', '-fsSL', '--max-time', '30', FEED + '?rev=' + read('git', 'rev-parse', 'HEAD')])
        if live == signed.read_bytes():
            print('已验证线上签名更新源', FEED)
            return
        time.sleep(10)
    raise SystemExit('更新源已推送，线上内容仍未确认，请检查 CDN。')


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        sys.exit('已中断。已生成的文件和草稿均保留。')
    except subprocess.CalledProcessError as error:
        sys.exit(f'{error.cmd[0]} 失败，退出码 {error.returncode}。')
