"""Distribution checks independent of an Apple account and an installed application."""
from datetime import datetime
from pathlib import Path
import plistlib
import runpy
import subprocess
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
camera = runpy.run_path(str(ROOT / 'scripts/check-camera-bundle.py'))


class SigningTests(unittest.TestCase):
    def test_controller_must_support_all_devices(self):
        team = 'ABC1234567'
        identifier = 'example.company.macrdp.controller'
        profile = dict(TeamIdentifier=[team], ExpirationDate=datetime(2044, 1, 1),
                       Entitlements={'com.apple.application-identifier': team + '.' + identifier,
                                     camera['INSTALL']: True},
                       ApplicationIdentifierPrefix=[team], DeveloperCertificates=[b'cert'])

        def verify(**changes):
            result = subprocess.CompletedProcess([], 0, stdout=plistlib.dumps(dict(profile, **changes)))
            with patch.object(subprocess, 'run', return_value=result):
                return camera['verify_profile'](Path('Example.app'), identifier, team, None)

        self.assertEqual(verify(ProvisionsAllDevices=True), [b'cert'])
        for settings in ({}, {'ProvisionsAllDevices': False},
                         {'ProvisionsAllDevices': True, 'ProvisionedDevices': ['test-device']}):
            with self.subTest(settings=settings), self.assertRaisesRegex(ValueError, 'all-device'):
                verify(**settings)
