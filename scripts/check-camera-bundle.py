#!/usr/bin/env python3
"""Check a packaged macrdp camera controller on macOS without launching or installing it."""
import argparse
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile


INSTALL = 'com.apple.developer.system-extension.install'
GROUPS = 'com.apple.security.application-groups'
DEVELOPER_ID = 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'


def check(condition, message):
    if not condition:
        raise ValueError(message)


def run(*args):
    proc = subprocess.run(args, capture_output=True)
    if proc.returncode:
        raise ValueError(f'{args[0]} failed on {args[-1]}: {proc.stderr.decode(errors="replace").strip()}')
    return proc


def read_plist(data, label):
    try:
        result = plistlib.loads(data)
    except plistlib.InvalidFileException as error:
        raise ValueError(f'{label}: no valid plist') from error
    check(isinstance(result, dict), f'{label}: expected a plist dictionary')
    return result


def grants(pattern, value):
    # Provisioning profiles can authorize explicit identifiers or a wildcard suffix.
    return isinstance(pattern, str) and (
        pattern == value or (pattern.endswith('*') and value.startswith(pattern[:-1])))


def verify_profile(bundle, identifier, team, group):
    profile_file = bundle / 'Contents/embedded.provisionprofile'
    # The extension's only App Group uses the macOS TeamID.name form. Apple
    # authorizes that form from the signature's Team ID, without a profile.
    team_group = group is not None and group.startswith(team + '.')
    if team_group and not profile_file.exists():
        return None
    profile = read_plist(run('/usr/bin/security', 'cms', '-D', '-i', profile_file).stdout, profile_file)
    check(team in profile['TeamIdentifier'], f'{bundle.name}: profile team mismatch')
    check(profile.get('ProvisionsAllDevices') is True and not profile.get('ProvisionedDevices'),
          f'{bundle.name}: expected an all-device Developer ID distribution profile')
    expires = profile['ExpirationDate'].replace(tzinfo=timezone.utc)
    check(expires > datetime.now(timezone.utc), f'{bundle.name}: profile expired')
    entitlements = profile['Entitlements']
    app_id = entitlements.get('com.apple.application-identifier', entitlements.get('application-identifier'))
    check(any(grants(app_id, prefix + '.' + identifier) for prefix in profile['ApplicationIdentifierPrefix']),
          f'{bundle.name}: profile does not grant the bundle ID')
    if group is None:
        check(entitlements.get(INSTALL) is True, f'{bundle.name}: profile lacks {INSTALL}')
    return profile['DeveloperCertificates']


def verify_bundle(bundle, info, group, mode, arch):
    identifier = info['CFBundleIdentifier']
    name = 'macrdptray' if group is None else 'macrdpcamera'
    check(info['CFBundleExecutable'] == name, f'{bundle.name}: expected executable {name}')
    arches = run('/usr/bin/lipo', '-archs', bundle / 'Contents/MacOS' / name).stdout.decode().split()
    check(arch in arches, f'{bundle.name}: missing {arch} slice')
    args = ['--verify', '--deep', '--strict', '--all-architectures']
    if mode != 'adhoc':
        args.append('-R=' + DEVELOPER_ID)
    run('/usr/bin/codesign', *args, bundle)
    bundle_team = None
    for slice_arch in arches:
        display = ['/usr/bin/codesign', '-d', '--architecture', slice_arch]
        details = run(*display, '--verbose=2', bundle).stderr.decode().splitlines()
        check(f'Identifier={identifier}' in details, f'{bundle.name}: signature identifier mismatch')
        entitlements = read_plist(run(*display, '--entitlements', '-', '--xml', bundle).stdout, bundle)
        if group is None:
            check(entitlements.get(INSTALL) is True, f'{bundle.name}: missing {INSTALL}')
        else:
            check(entitlements.get('com.apple.security.app-sandbox') is True,
                  f'{bundle.name}: camera extension needs app sandbox')
            check(group in entitlements.get(GROUPS, []), f'{bundle.name}: Mach service must match App Group')
        if mode == 'adhoc':
            check('Signature=adhoc' in details, f'{bundle.name}: expected ad-hoc signature')
            continue
        team = next((line.split('=', 1)[1] for line in details if line.startswith('TeamIdentifier=')), '')
        check(re.fullmatch(r'[A-Z0-9]{10}', team) and bundle_team in (None, team),
              f'{bundle.name}: missing or inconsistent signing team')
        bundle_team = team
        if group is not None:
            check(group.startswith(team + '.'), f'{bundle.name}: Mach service has wrong team prefix')
        certificates = verify_profile(bundle, identifier, team, group)
        if certificates is not None:
            with tempfile.TemporaryDirectory() as temp:
                prefix = Path(temp) / 'signer'
                run(*display, f'--extract-certificates={prefix}', bundle)
                check((Path(temp) / 'signer0').read_bytes() in certificates,
                      f'{bundle.name}: profile does not authorize the signing certificate')
    return bundle_team


def verify(controller, mode, arch):
    controller = controller.resolve(strict=True)
    info = read_plist((controller / 'Contents/Info.plist').read_bytes(), controller)
    controller_id = info['CFBundleIdentifier']
    check(info['CFBundlePackageType'] == 'APPL' and controller_id.endswith('.macrdp.controller'),
          'expected the macrdp controller bundle')
    camera_id = controller_id + '.camera'
    camera = controller / 'Contents/Library/SystemExtensions' / (camera_id + '.systemextension')
    check(camera.is_dir() and not camera.is_symlink(), f'missing embedded {camera.name}')
    camera_info = read_plist((camera / 'Contents/Info.plist').read_bytes(), camera)
    check(camera_info['CFBundleIdentifier'] == camera_id and camera_info['CFBundlePackageType'] == 'SYSX',
          'camera bundle ID or package type mismatch')
    check('MacOSX' in camera_info['CFBundleSupportedPlatforms'], 'camera must support MacOSX')
    check(camera_info['CFBundleShortVersionString'] == info['CFBundleShortVersionString'],
          'camera and controller versions differ')
    group = camera_info['CMIOExtension']['CMIOExtensionMachServiceName']
    check(isinstance(group, str) and group.strip(), 'camera has no Mach service')
    camera_team = verify_bundle(camera, camera_info, group, mode, arch)
    host_team = verify_bundle(controller, info, None, mode, arch)
    if mode != 'adhoc':
        check(camera_team == host_team, 'controller and camera signing teams differ')
    if mode == 'distribution':
        run('/usr/bin/xcrun', 'stapler', 'validate', controller)
        run('/usr/sbin/spctl', '--assess', '--type', 'execute', controller)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('controller', type=Path, metavar='CONTROLLER.app')
    parser.add_argument('--arch', default='arm64')
    parser.add_argument('--mode', required=True, choices=('adhoc', 'signed', 'distribution'),
                        help='ad-hoc structure only, signed Developer ID build, or notarized distribution')
    args = parser.parse_args()
    try:
        verify(args.controller, args.mode, args.arch)
    except (KeyError, OSError, ValueError) as error:
        parser.exit(1, f'camera bundle check failed: {error}\n')
    print({
        'adhoc': 'Camera bundle structure and ad-hoc signatures OK (activation not validated).',
        'signed': 'Camera bundle, Developer ID signatures and provisioning checks passed (before notarization).',
        'distribution': 'Camera bundle, Developer ID, provisioning and notarization checks passed (activation not tested).',
    }[args.mode])
