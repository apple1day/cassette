#!/usr/bin/env bash
# Cassette: back up matching profiles, provision, rebuild, verify and install.
# Requires macOS, Xcode 26+, Python 3, a signed-in Xcode account and a paired device.
# Usage: bash refresh-cassette-signing.sh [--personal] [--force-renew] [repository-directory] [device-UDID]
set -euo pipefail
umask 077

fail() { printf '\n错误：%s\n' "$*" >&2; exit 1; }
cassette_scheme=Cassette
cassette_force_renew=0
cassette_positionals=()
cassette_usage() {
  printf '%s\n' \
    '用法：bash refresh-cassette-signing.sh [--personal] [--force-renew] [Cassette 项目目录] [iPhone/iPad UDID]' \
    '默认构建 Cassette 并签名安装主 App 和桌面小组件。添加 --personal 可用 CassettePersonal 单独签名安装主 App。' \
    '默认仅备份并保留缓存。--force-renew 会先备份，再移走当前 Team 下 Cassette 专用描述文件，促使 Xcode 重新请求。' \
    '强制模式保留其他 App、其他 Team、共享通配描述文件；失败或中断时恢复移走的文件，不覆盖新生成文件。' \
    '--personal 与 --force-renew 可组合，顺序不限。最终是否续期以实际到期时间比较为准，不保证重置为七天。' \
    '省略目录时使用脚本所在的仓库根目录；仅连接一台可用真机时自动选中。' \
    '先保存并完全退出 Xcode；手机需解锁、信任此 Mac 并开启开发者模式。' \
    '工程须已配置原来的 Team 和自动签名；依赖使用 Swift Package Manager。' \
    '脚本不切换 Git 分支、不重建工程、不卸载 App、不撤销证书。' \
    '退出码 0：签名/安装完成；1：执行失败；2：安装完成但有效期未延长。'
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --personal) cassette_scheme=CassettePersonal ;;
    --force-renew) cassette_force_renew=1 ;;
    --help|-h) cassette_usage; exit 0 ;;
    --) shift; cassette_positionals+=("$@"); break ;;
    -*) fail "未知选项：$1；使用 --help 查看用法。" ;;
    *) cassette_positionals+=("$1") ;;
  esac
  shift
done
# The conditional expansion also works with nounset in macOS's Bash 3.2.
set -- ${cassette_positionals[@]+"${cassette_positionals[@]}"}
[[ $# -le 2 ]] || fail '最多接收项目目录和设备 UDID 两个参数。'
[[ "$(uname -s)" == Darwin ]] || fail '请在安装完整 Xcode 的 Mac 上运行。'
if pgrep -x Xcode >/dev/null; then
  fail '请先保存工程，按 Command + Q 完全退出 Xcode，再运行。'
fi
for cassette_tool in xcodebuild xcrun python3 security codesign; do
  command -v "$cassette_tool" >/dev/null || fail "未找到 $cassette_tool，请先安装/选择完整 Xcode。"
done
cassette_xcode_version="$(xcodebuild -version)" || fail 'Xcode 尚不可用，请先打开 Xcode 完成首次设置。'
[[ "$cassette_xcode_version" =~ Xcode[[:space:]]([0-9]+) ]] || fail '无法识别 Xcode 版本。'
[[ "${BASH_REMATCH[1]}" -ge 26 ]] || fail '此 Cassette 工程需要 Xcode 26 或更新版本。'
xcrun --find devicectl >/dev/null || fail '需要 Xcode 26 或更新版本及其 devicectl。'

cassette_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cassette_root="$(cd "${1:-$cassette_script_dir}" && pwd -P)" || fail '项目目录不存在。'
cassette_project="$cassette_root/Cassette.xcodeproj"
[[ -f "$cassette_project/project.pbxproj" ]] || fail '这里没有 Cassette.xcodeproj，请指定 cassette 仓库根目录。'
[[ -f "$cassette_project/xcshareddata/xcschemes/$cassette_scheme.xcscheme" ]] || fail "缺少共享的 $cassette_scheme scheme，请先拉取完整仓库。"
cd "$cassette_root"
cassette_tmp="$(mktemp -d "${TMPDIR:-/tmp}/cassette-signing-refresh.XXXXXX")"
cassette_backup=
cassette_restore_needed=0
cassette_cleanup() {
  local cassette_status=$?
  trap - EXIT INT TERM HUP
  if [[ "$cassette_restore_needed" == 1 ]]; then
    printf '\n安装尚未确认完成，恢复本次强制续签移走的描述文件。\n' >&2
    if ! cassette_helper restore "$cassette_backup"; then
      printf '自动恢复未全部完成，请按 %s/profile-manifest.json 中的 original / backup 路径恢复；备份已保留。\n' "$cassette_backup" >&2
      cassette_status=1
    fi
  fi
  rm -rf -- "$cassette_tmp"
  exit "$cassette_status"
}
trap cassette_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
cassette_derived="$HOME/Library/Developer/Xcode/DerivedData/${cassette_scheme}-SignRefresh"

cat > "$cassette_tmp/helper.py" <<'PY'
import datetime as dt
import fnmatch
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

UTC = dt.timezone.utc
def date(value):
    if not isinstance(value, dt.datetime):
        raise ValueError('描述文件缺少有效日期。')
    return value.replace(tzinfo=UTC) if value.tzinfo is None else value.astimezone(UTC)
def stamp(value):
    return date(value).astimezone().strftime('%Y-%m-%d %H:%M:%S %Z')
def profile(path):
    raw = subprocess.run(['security', 'cms', '-D', '-i', str(path)],
                         capture_output=True, check=True).stdout
    return plistlib.loads(raw)
def eligible(p, bundle, team, device):
    appid = p.get('Entitlements', {}).get('application-identifier', '')
    pattern = appid.split('.', 1)[1] if '.' in appid else ''
    devices = [str(x).lower() for x in p.get('ProvisionedDevices', [])]
    return (team in p.get('TeamIdentifier', []) and bool(pattern)
            and fnmatch.fnmatchcase(bundle, pattern)
            and (device.lower() in devices or p.get('ProvisionsAllDevices') is True))
def app_components(app):
    app = pathlib.Path(app)
    return [app, *sorted((app / 'PlugIns').glob('*.appex'))]
def baseline_entry(p):
    appid = p.get('Entitlements', {}).get('application-identifier', '')
    return {'pattern': appid.split('.', 1)[1] if '.' in appid else '',
            'expiration': date(p['ExpirationDate']).isoformat()}
def write_manifest(backup, records):
    # Publish a complete recovery journal before removing any original file.
    pending = backup / 'profile-manifest.json.tmp'
    pending.write_text(json.dumps(records, ensure_ascii=False, indent=2))
    pending.replace(backup / 'profile-manifest.json')
def restore_profiles(backup):
    manifest = pathlib.Path(backup, 'profile-manifest.json')
    if not manifest.exists():
        return
    failed = False
    for record in json.loads(manifest.read_text()):
        if not record.get('remove_requested', False):
            continue
        original, saved = pathlib.Path(record['original']), pathlib.Path(record['backup'])
        if original.exists() or original.is_symlink():
            print('保留当前位置已有文件，不覆盖：' + str(original))
            continue
        pending = None
        try:
            if not saved.is_file() or saved.is_symlink():
                raise ValueError('备份文件缺失或不是普通文件：' + str(saved))
            original.parent.mkdir(parents=True, exist_ok=True)
            # Complete a temporary copy first; linking publishes it without
            # overwriting a profile that Xcode might recreate during recovery.
            with tempfile.NamedTemporaryFile(dir=str(original.parent), prefix='.cassette-restore-', delete=False) as stream:
                pending = pathlib.Path(stream.name)
            shutil.copy2(str(saved), str(pending))
            os.link(str(pending), str(original))
            print('已恢复：' + str(original))
        except FileExistsError:
            print('保留当前位置已有文件，不覆盖：' + str(original))
        except (OSError, ValueError) as exc:
            failed = True
            print('恢复失败：%s；备份仍在 %s' % (exc, saved), file=sys.stderr)
        finally:
            if pending is not None:
                pending.unlink(missing_ok=True)
    if failed:
        raise ValueError('部分描述文件未能恢复，请根据备份清单手动处理。')
def run():
    scheme, mode, *args = sys.argv[1:]
    personal = scheme == 'CassettePersonal'
    if mode == 'device':
        source, out, requested = args
        devices = json.loads(pathlib.Path(source).read_text())
        if not isinstance(devices, list):
            raise ValueError('无法解析 xcdevice 的设备列表。')
        devices = [d for d in devices if not d.get('simulator', False)
                   and d.get('platform') == 'com.apple.platform.iphoneos'
                   and d.get('available') is True and d.get('identifier')]
        matches = [d for d in devices if not requested or d['identifier'].lower() == requested.lower()]
        if len(matches) != 1:
            for d in devices:
                print('可用真机：%s  UDID=%s' % (d.get('name', '未命名'), d['identifier']), file=sys.stderr)
            raise ValueError('请只连接一台可用 iPhone/iPad，或把上面对应 UDID 作为脚本第二个参数。'
                             '若无设备，请解锁手机、信任此 Mac 并开启开发者模式。')
        chosen = matches[0]
        pathlib.Path(out, 'device').write_text(chosen['identifier'])
        print('目标设备：%s (%s)' % (chosen.get('name', 'iPhone/iPad'), chosen['identifier']))
    elif mode == 'settings':
        source, out = args
        items = json.loads(pathlib.Path(source).read_text())
        matches = [x['buildSettings'] for x in items if x.get('target') == scheme]
        if len(matches) != 1:
            raise ValueError(f'没有唯一的 {scheme} 主 App target，已停止。')
        settings = matches[0]
        bundle = settings.get('PRODUCT_BUNDLE_IDENTIFIER', '')
        team = settings.get('DEVELOPMENT_TEAM', '')
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]+', bundle) or '.' not in bundle:
            raise ValueError('工程没有可用的 Bundle Identifier。')
        if bundle == 'com.anxiong.nicevideos' or bundle.startswith('com.anxiong.nicevideos.'):
            raise ValueError('这个 Cassette target 使用了 NiceVideos 的 Bundle ID，请先修正工程。')
        if not re.fullmatch(r'[A-Z0-9]{10}', team):
            raise ValueError('工程未配置有效 Team。请在 Xcode 的 Signing & Capabilities 选择原来的 Team，保存并退出后重试。')
        if settings.get('CODE_SIGN_STYLE') != 'Automatic':
            raise ValueError(f'当前不是自动签名。请在 {scheme} target 勾选 Automatically manage signing，保留原 Team 和 Bundle ID，保存并退出后重试。')
        product = settings.get('FULL_PRODUCT_NAME', '')
        directory = pathlib.Path(settings.get('TARGET_BUILD_DIR', ''))
        if not directory.is_absolute() or pathlib.Path(product).name != product or not product.endswith('.app'):
            raise ValueError('无法确认本次 App 构建输出路径，已停止。')
        for name, value in [('bundle', bundle), ('team', team), ('app', str(directory / product))]:
            pathlib.Path(out, name).write_text(value)
        print(f'当前构建目标：{scheme}\nBundle ID：{bundle}\nTeam：{team}')
    elif mode == 'backup':
        home, backup, bundle, team, device, app, force_flag = args
        force = force_flag == '1'
        backup = pathlib.Path(backup)
        records, baselines = [], []
        write_manifest(backup, records)
        old_components = [pathlib.Path(app)] if personal else app_components(app)
        for old_component in old_components:
            try:
                with (old_component / 'Info.plist').open('rb') as stream:
                    old_id = plistlib.load(stream).get('CFBundleIdentifier', '')
                if personal and old_id != bundle:
                    continue
                if old_id != bundle and not old_id.startswith(bundle + '.'):
                    continue
                p = profile(old_component / 'embedded.mobileprovision')
                if eligible(p, old_id, team, device):
                    baselines.append(baseline_entry(p))
            except (ValueError, KeyError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException):
                pass
        folders = ['Library/Developer/Xcode/UserData/Provisioning Profiles',
                   'Library/MobileDevice/Provisioning Profiles']
        for folder in folders:
            for file in sorted((pathlib.Path(home) / folder).glob('*.mobileprovision')):
                if not file.is_file() or file.is_symlink():
                    continue
                try:
                    p = profile(file)
                    appid = p.get('Entitlements', {}).get('application-identifier', '')
                    suffix = appid.split('.', 1)[1] if '.' in appid else ''
                    if team not in p.get('TeamIdentifier', []):
                        continue
                    if personal and suffix != bundle:
                        continue
                    if eligible(p, suffix if '*' not in suffix else bundle, team, device):
                        if suffix == bundle or suffix.startswith(bundle + '.') or '*' in suffix:
                            baselines.append(baseline_entry(p))
                    if '*' in suffix:
                        if fnmatch.fnmatchcase(bundle, suffix):
                            print('保留共享通配描述文件：%s（可能被其他 App 使用）' % appid)
                        continue
                    if suffix != bundle and not suffix.startswith(bundle + '.'):
                        continue
                    expiry = stamp(p['ExpirationDate'])
                except (ValueError, KeyError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException):
                    continue
                dest = backup / 'profiles' / str(len(records) + 1) / file.name
                dest.parent.mkdir(parents=True, exist_ok=True)
                record = {'original': str(file), 'backup': str(dest), 'application_id': appid,
                          'uuid': p.get('UUID', ''), 'expiration': expiry,
                          'remove_requested': force}
                # Never remove an original until its backup and recovery record
                # both exist. A partially completed run can then be rolled back.
                shutil.copy2(str(file), str(dest))
                records.append(record)
                write_manifest(backup, records)
                if force:
                    file.unlink()
                print('%s：%s；旧到期时间：%s' % ('已备份并移走' if force else '已备份', appid, expiry))
        (backup / 'baseline.json').write_text(json.dumps({'profiles': baselines, 'force_renew': force}))
        print('共%s %d 份当前 Team 的 Cassette 描述文件。' % ('备份并移走' if force else '备份', len(records)))
    elif mode == 'restore':
        backup, = args
        restore_profiles(backup)
    elif mode == 'verify':
        app, bundle, team, device, backup = args
        app, backup = pathlib.Path(app), pathlib.Path(backup)
        if personal and any(app.rglob('*.appex')):
            raise ValueError('CassettePersonal 构建产物含有嵌入扩展，已停止安装。')
        baseline = json.loads((backup / 'baseline.json').read_text())
        baselines = baseline['profiles']
        components, new_dates, old_dates = [], [], []
        for component in app_components(app):
            if component.is_symlink():
                raise ValueError('App/扩展路径为符号链接，已停止安装。')
            with (component / 'Info.plist').open('rb') as stream:
                component_id = plistlib.load(stream).get('CFBundleIdentifier', '')
            if (component == app and component_id != bundle) or (
                    component != app and not component_id.startswith(bundle + '.')):
                raise ValueError('生成的 App/扩展 Bundle ID 不匹配，已停止安装：' + component.name)
            p = profile(component / 'embedded.mobileprovision')
            if not eligible(p, component_id, team, device):
                raise ValueError('新包描述文件与 Bundle ID / Team / 设备不匹配，已停止安装：' + component.name)
            expires = date(p['ExpirationDate'])
            if expires <= dt.datetime.now(UTC):
                raise ValueError('新包包含已过期描述文件，已停止安装：' + component.name)
            new_dates.append(expires)
            old_candidates = [dt.datetime.fromisoformat(x['expiration']) for x in baselines
                              if fnmatch.fnmatchcase(component_id, x['pattern'])]
            if old_candidates:
                old_dates.append(max(old_candidates))
            summary = {'bundle_id': component_id, 'uuid': p.get('UUID', ''),
                       'creation': stamp(p['CreationDate']), 'expiration': stamp(p['ExpirationDate'])}
            components.append(summary)
            print('签名组件：%s\n描述文件 UUID：%s\n创建时间：%s\n到期时间：%s\n' %
                  (component_id, summary['uuid'], summary['creation'], summary['expiration']))
        expires = min(new_dates)
        # Compare complete sets of app/extension profiles, not an app date with
        # an unrelated widget or another team's profile.
        old = min(old_dates) if len(old_dates) == len(components) else None
        result = {'components': components, 'expiration': stamp(expires),
                  'baseline_expiration': stamp(old) if old else None,
                  'extended': expires > old if old else None,
                  'force_renew': baseline.get('force_renew', False)}
        (backup / 'signing-result.json').write_text(json.dumps(result, ensure_ascii=False, indent=2))
    elif mode == 'result':
        backup, = args
        result = json.loads(pathlib.Path(backup, 'signing-result.json').read_text())
        label = '主 App 到期时间' if personal else 'App 与扩展中最早到期时间'
        old_scope = '旧主 App 描述文件' if personal else '旧 App/扩展描述文件组合'
        print(f"\n重新签名并覆盖安装完成。{label}：{result['expiration']}")
        print('请打开小熊音乐（Cassette）→ 我的 → 签名有效期 → 重新检查签名与提醒。')
        if not personal:
            print('App 内显示的是主 App 的到期时间；本脚本汇总主 App 与 Widget 中最早到期的一项。')
        if result['extended'] is False:
            print(f"注意：有效期未超过本机{old_scope}的到期时间：{result['baseline_expiration']}。")
            print('本次完成了重新签名和安装，但尚不能认定已续期；Apple 可能返回或复用了同一期限的描述文件。')
            if result.get('force_renew', False):
                print('本次已执行 --force-renew；本地缓存处理不能保证 Apple 签发更晚的到期时间。')
            else:
                print('可在原命令中添加 --force-renew，备份并移走专用缓存后重新请求描述文件。')
            return 2
        if result['extended'] is True:
            print(f"有效期已延长。本机{old_scope}到期时间：{result['baseline_expiration']}。")
        else:
            print(f'本机没有完整的{old_scope}可供比较。以上为本次实际到期时间。')
    else:
        raise ValueError('未知内部操作。')
    return 0
try:
    sys.exit(run())
except (ValueError, KeyError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException) as exc:
    print('错误：' + str(exc), file=sys.stderr)
    sys.exit(1)
PY

cassette_helper() { python3 "$cassette_tmp/helper.py" "$cassette_scheme" "$@"; }

printf '\n[1/5] 检查真机与工程签名配置\n'
xcrun xcdevice list --timeout 10 > "$cassette_tmp/devices.json" || fail '无法读取真机列表。'
cassette_helper device "$cassette_tmp/devices.json" "$cassette_tmp" "${2:-${CASSETTE_DEVICE_ID:-}}"
cassette_device="$(cat "$cassette_tmp/device")"
cassette_args=(-project "$cassette_project" -scheme "$cassette_scheme" -configuration Debug -sdk iphoneos
  -destination "platform=iOS,id=$cassette_device" -destination-timeout 30
  -derivedDataPath "$cassette_derived" -disableAutomaticPackageResolution)
if [[ "$cassette_scheme" == Cassette ]]; then
  cassette_args+=("CASSETTE_DEBUG_WIDGET_EXCLUSION=")
fi
if ! xcodebuild "${cassette_args[@]}" -showBuildSettings -json > "$cassette_tmp/settings.json" 2> "$cassette_tmp/settings.err"; then
  cat "$cassette_tmp/settings.err" >&2
  fail '无法读取工程配置；请先确认 Cassette.xcodeproj 能在 Xcode 中正常打开且 SPM 依赖已解析。'
fi
cassette_helper settings "$cassette_tmp/settings.json" "$cassette_tmp"
cassette_bundle="$(cat "$cassette_tmp/bundle")"
cassette_team="$(cat "$cassette_tmp/team")"
cassette_app="$(cat "$cassette_tmp/app")"

cassette_backup="$HOME/Desktop/Cassette-Profiles-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$cassette_backup"
printf '\n[2/5] 备份当前 App 的描述文件\n备份及日志：%s\n' "$cassette_backup"
if [[ "$cassette_force_renew" == 1 ]]; then
  printf '%s\n' '模式：强制续签；备份后移走当前 Team 下 Cassette 专用缓存，保留共享通配描述文件。'
  cassette_restore_needed=1
else
  printf '%s\n' '模式：普通重签；保留缓存。需要重新请求描述文件时添加 --force-renew。'
fi
cassette_helper backup "$HOME" "$cassette_backup" "$cassette_bundle" "$cassette_team" "$cassette_device" "$cassette_app" "$cassette_force_renew"

printf '\n[3/5] 联网请求签名资产，清理专用构建输出并重新编译\n'
if ! xcodebuild "${cassette_args[@]}" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$cassette_team" \
  PROVISIONING_PROFILE= PROVISIONING_PROFILE_SPECIFIER= CODE_SIGNING_ALLOWED=YES \
  -quiet clean build 2>&1 | tee "$cassette_backup/build.log"; then
  printf '\n构建失败，尚未安装到手机。备份及完整日志：%s\n' "$cassette_backup" >&2
  printf '%s\n' '请检查日志中的第一条签名错误；若提示账号/登录失效，先在 Xcode Settings → Accounts 重新登录。' \
    '若提示依赖下载失败，请检查 Swift Package Manager 的网络或访问权限后重试。' >&2
  exit 1
fi

printf '\n[4/5] 验证实际 App 签名与嵌入描述文件\n'
[[ -d "$cassette_app" ]] || fail "未找到构建产物：$cassette_app"
codesign --verify --deep --strict "$cassette_app" || fail 'App 签名校验未通过，已停止安装。'
cassette_helper verify "$cassette_app" "$cassette_bundle" "$cassette_team" "$cassette_device" "$cassette_backup"

printf '\n[5/5] 覆盖安装到已选中的真机\n'
if ! xcrun devicectl device install app --device "$cassette_device" "$cassette_app" 2>&1 | tee "$cassette_backup/install.log"; then
  printf '\n构建和签名已完成，但设备安装失败。请解锁手机并检查信任/开发者模式。\n日志：%s\n' "$cassette_backup/install.log" >&2
  exit 1
fi
# An installed, verified build owns the new caches, even when Apple returned
# the same expiry (result exit code 2). Do not reintroduce old profiles then.
cassette_restore_needed=0
# Publish installation evidence only after devicectl succeeds. A receipt error
# must not turn a completed install into a failure or restore the old caches.
if ! python3 "$cassette_script_dir/scripts/signing_receipt.py" record \
  --app-key cassette --app "$cassette_app" --device "$cassette_device" \
  --bundle-id "$cassette_bundle"; then
  printf '%s\n' '警告：App 已安装，但统一签名检查记录未更新，原记录仍保留；请以本次实际到期时间和 App 内检查为准。' >&2
fi
cassette_helper result "$cassette_backup"
