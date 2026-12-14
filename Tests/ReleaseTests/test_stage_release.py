import hashlib
import importlib.util
from datetime import date
import json
from pathlib import Path
import contextlib
import io
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / 'scripts/stage-public-release.py'
spec = importlib.util.spec_from_file_location('stage_release', SCRIPT)
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


class PublicationGuardsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='dilated-publish-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        version = '1.0.0-beta.1'
        self.manifest = {
            'version': version, 'build': '2', 'candidate': False, 'tag': f'v{version}',
            'sourceRevision': 'a' * 40, 'architecture': 'arm64', 'minimumMacOS': '26.0',
            'archive': f'Dilated-{version}-macos-arm64.zip',
            'dmg': f'Dilated-{version}-macos-arm64.dmg',
            'notarizationStatus': 'Accepted', 'dmgNotarizationStatus': 'Accepted',
        }
        for key in stage.DISTRIBUTION_CHECKS:
            self.manifest[key] = True
        for prefix, field in [('archive', 'archive'), ('dmg', 'dmg')]:
            path = self.root / self.manifest[field]
            path.write_bytes(f'{prefix} release fixture'.encode())
            self.manifest[prefix + 'SHA256'] = hashlib.sha256(path.read_bytes()).hexdigest()
            self.manifest[prefix + 'Bytes'] = path.stat().st_size
        self.save()

    def save(self):
        (self.root / 'release-manifest.json').write_text(json.dumps(self.manifest))

    def acceptance(self):
        return {
            key: self.manifest[key]
            for key in ['version', 'build', 'sourceRevision', 'archiveSHA256', 'dmgSHA256']
        } | {'checks': {
            key: {'status': 'passed', 'machine': 'primary-mac',
                  'macOS': '27.0' if key == 'macOS27ClosedLid' else '26.6.2',
                  'evidence': 'Automated publication fixture, not hardware evidence.'}
            for key in stage.ACCEPTANCE_CHECKS
        }}

    def test_only_checked_tagged_release_artifacts_can_be_staged(self):
        self.assertEqual(stage.validate_archive(self.root), self.manifest)
        for field, value in [('candidate', True), ('tag', None), ('updatesEnabled', False), ('notarizationStatus', 'Invalid'), ('dmgGatekeeperAccepted', False), ('architecture', 'x86_64')]:
            with self.subTest(field=field):
                original = self.manifest[field]
                self.manifest[field] = value
                self.save()
                with self.assertRaises(RuntimeError):
                    stage.validate_archive(self.root)
                self.manifest[field] = original

    def test_changed_bytes_or_unsafe_version_cannot_be_published(self):
        (self.root / self.manifest['archive']).write_bytes(b'changed after checking')
        with self.assertRaisesRegex(RuntimeError, 'checksum'):
            stage.validate_archive(self.root)
        self.manifest['version'] = '../escape'
        self.save()
        with self.assertRaisesRegex(RuntimeError, 'version'):
            stage.validate_archive(self.root)

    def test_acceptance_must_cover_exact_artifacts_both_systems(self):
        record = self.acceptance()
        stage.validate_acceptance(record, self.manifest)
        for field in ['archiveSHA256', 'sourceRevision', 'build']:
            invalid = self.acceptance()
            invalid[field] = 'different'
            with self.assertRaisesRegex(RuntimeError, 'match'):
                stage.validate_acceptance(invalid, self.manifest)
        for check in stage.ACCEPTANCE_CHECKS:
            invalid = self.acceptance()
            invalid['checks'][check]['status'] = 'pending'
            with self.assertRaisesRegex(RuntimeError, 'acceptance'):
                stage.validate_acceptance(invalid, self.manifest)
        record['checks']['macOS27ClosedLid']['macOS'] = '26.6.2'
        with self.assertRaisesRegex(RuntimeError, 'macOS 27'):
            stage.validate_acceptance(record, self.manifest)

    def test_a_ga_record_from_a_single_machine_is_accepted_and_a_leftover_second_mac_entry_is_ignored(self):
        record = self.acceptance()
        self.assertEqual({check['machine'] for check in record['checks'].values()}, {'primary-mac'})
        summary = stage.validate_acceptance(record, self.manifest)
        self.assertEqual(summary['passed'], list(stage.ACCEPTANCE_CHECKS))
        record['checks']['cleanInstallSecondMac'] = {
            'status': 'passed', 'machine': 'primary-mac', 'macOS': '26.6.2', 'evidence': 'Leftover.'}
        self.assertEqual(stage.validate_acceptance(record, self.manifest), summary)

    def beta_acceptance(self):
        record = self.acceptance()
        for key, check in record['checks'].items():
            if key not in stage.PRERELEASE_REQUIRED_CHECKS and key != 'macOS26ClosedLid':
                check['status'] = 'notRun'
                check['evidence'] = 'Not run for this beta.'
        record['checks']['sudoRuleRevoked']['status'] = 'failed'
        return record

    def use_ga_version(self):
        self.manifest['version'] = '1.0.0'
        self.save()

    def test_a_prerelease_accepts_the_required_checks_and_names_the_rest(self):
        summary = stage.validate_acceptance(self.beta_acceptance(), self.manifest)
        required = list(stage.PRERELEASE_REQUIRED_CHECKS) + ['macOS26ClosedLid']
        self.assertTrue(summary['prerelease'])
        self.assertEqual(summary['passed'], [key for key in stage.ACCEPTANCE_CHECKS if key in required])
        self.assertEqual(summary['failed'], ['sudoRuleRevoked'])
        self.assertEqual(summary['notRun'], [
            key for key in stage.ACCEPTANCE_CHECKS if key not in required and key != 'sudoRuleRevoked'])
        full = stage.validate_acceptance(self.acceptance(), self.manifest)
        self.assertEqual(full, {'prerelease': True, 'passed': list(stage.ACCEPTANCE_CHECKS), 'failed': [], 'notRun': []})

    def test_a_prerelease_record_cannot_omit_or_skimp_on_any_check(self):
        def without_key(record):
            del record['checks']['rebootRecovery']

        def pending(record):
            record['checks']['rebootRecovery']['status'] = 'pending'

        def empty_evidence(record):
            record['checks']['rebootRecovery']['evidence'] = '  '

        def passed_without_machine(record):
            record['checks']['heartbeatExpiry'].pop('machine')

        def passed_without_macos(record):
            record['checks']['heartbeatExpiry']['macOS'] = ''

        def required_not_run(record):
            record['checks']['stopResume']['status'] = 'notRun'

        def required_failed(record):
            record['checks']['heartbeatExpiry']['status'] = 'failed'

        for mutate in [without_key, pending, empty_evidence, passed_without_machine,
                       passed_without_macos, required_not_run, required_failed]:
            with self.subTest(mutate=mutate.__name__):
                record = self.beta_acceptance()
                mutate(record)
                with self.assertRaisesRegex(RuntimeError, 'acceptance'):
                    stage.validate_acceptance(record, self.manifest)

    def test_a_prerelease_still_applies_the_macos_27_rule_when_passed(self):
        record = self.beta_acceptance()
        record['checks']['macOS27ClosedLid'] = {
            'status': 'passed', 'machine': 'second-mac', 'macOS': '26.6.2', 'evidence': 'Fixture.'}
        with self.assertRaisesRegex(RuntimeError, 'macOS 27'):
            stage.validate_acceptance(record, self.manifest)
        record = self.beta_acceptance()
        record['checks']['macOS27ClosedLid']['macOS'] = '26.6.2'
        stage.validate_acceptance(record, self.manifest)

    def test_a_prerelease_needs_a_closed_lid_pass_on_either_macos_and_names_the_other(self):
        record = self.beta_acceptance()
        record['checks']['macOS26ClosedLid']['status'] = 'notRun'
        with self.assertRaisesRegex(RuntimeError, 'one of macOS26ClosedLid, macOS27ClosedLid'):
            stage.validate_acceptance(record, self.manifest)
        record['checks']['macOS27ClosedLid'] = {
            'status': 'passed', 'machine': 'primary-mac', 'macOS': '27.0', 'evidence': 'Fixture.'}
        summary = stage.validate_acceptance(record, self.manifest)
        self.assertIn('macOS27ClosedLid', summary['passed'])
        self.assertIn('macOS26ClosedLid', summary['notRun'])
        self.assertFalse(stage.acceptance_verified(summary))
        latest = stage.latest_metadata(self.manifest, summary)
        self.assertIn('macOS26ClosedLid', latest['unverified'])
        self.assertNotIn('macOS27ClosedLid', latest['unverified'])

    def test_the_macos_26_lid_check_must_run_on_macos_26(self):
        record = self.beta_acceptance()
        record['checks']['macOS26ClosedLid']['macOS'] = '27.0'
        with self.assertRaisesRegex(RuntimeError, 'macOS 26'):
            stage.validate_acceptance(record, self.manifest)
        self.use_ga_version()
        record = self.acceptance()
        record['version'] = '1.0.0'
        record['checks']['macOS26ClosedLid']['macOS'] = '27.0'
        with self.assertRaisesRegex(RuntimeError, 'macOS 26'):
            stage.validate_acceptance(record, self.manifest)

    def test_a_prerelease_still_matches_the_exact_artifacts(self):
        record = self.beta_acceptance()
        record['dmgSHA256'] = 'different'
        with self.assertRaisesRegex(RuntimeError, 'match'):
            stage.validate_acceptance(record, self.manifest)

    def test_a_ga_version_keeps_the_full_gate(self):
        self.use_ga_version()
        summary = stage.validate_acceptance(self.acceptance(), self.manifest)
        self.assertEqual(summary, {'prerelease': False, 'passed': list(stage.ACCEPTANCE_CHECKS), 'failed': [], 'notRun': []})
        with self.assertRaisesRegex(RuntimeError, 'acceptance'):
            stage.validate_acceptance(self.beta_acceptance(), self.manifest)
        partial = self.acceptance()
        del partial['checks']['nativeUI']
        with self.assertRaisesRegex(RuntimeError, 'acceptance'):
            stage.validate_acceptance(partial, self.manifest)

    def test_a_ga_without_an_acceptance_file_gets_the_standing_waiver(self):
        self.use_ga_version()
        record = stage.load_acceptance(None, self.root, self.manifest, today=date(2026, 11, 29))
        saved = json.loads((self.root / 'acceptance.json').read_text())
        self.assertEqual(saved, record)
        self.assertEqual(set(record['checks']), set(stage.ACCEPTANCE_CHECKS))
        self.assertEqual(len(record['checks']), 14)
        for check in record['checks'].values():
            self.assertEqual(check, {'status': 'notRun', 'machine': 'none', 'macOS': 'none',
                                     'evidence': stage.STANDING_WAIVER_EVIDENCE})
        self.assertEqual(record['ownerWaiver']['by'], 'Scott Benson')
        self.assertEqual(record['ownerWaiver']['date'], '2026-11-29')
        self.assertEqual(record['ownerWaiver']['checks'], list(stage.ACCEPTANCE_CHECKS))
        summary = stage.validate_acceptance(record, self.manifest)
        self.assertEqual(summary['notRun'], list(stage.ACCEPTANCE_CHECKS))
        self.assertEqual(summary['passed'], [])
        self.assertFalse(stage.acceptance_verified(summary))
        self.assertEqual(stage.latest_metadata(self.manifest, summary)['unverified'],
                         list(stage.ACCEPTANCE_CHECKS))

    def test_an_explicit_acceptance_file_wins_over_the_standing_waiver(self):
        self.use_ga_version()
        path = self.root / 'explicit.json'
        path.write_text(json.dumps(self.acceptance()))
        record = stage.load_acceptance(path, self.root, self.manifest)
        self.assertEqual(record, self.acceptance())
        self.assertNotIn('ownerWaiver', record)
        self.assertFalse((self.root / 'acceptance.json').exists())
        self.assertTrue(stage.acceptance_verified(stage.validate_acceptance(record, self.manifest)))

    def test_an_existing_real_acceptance_record_is_kept_and_blocks_the_waiver(self):
        self.use_ga_version()
        target = self.root / 'acceptance.json'
        target.write_text(json.dumps(self.acceptance()))
        before = target.read_text()
        with self.assertRaisesRegex(RuntimeError, 'already holds an acceptance record'):
            stage.load_acceptance(None, self.root, self.manifest)
        self.assertEqual(target.read_text(), before)

    def test_an_existing_standing_waiver_is_regenerated(self):
        self.use_ga_version()
        stage.load_acceptance(None, self.root, self.manifest, today=date(2026, 11, 28))
        self.manifest['dmgSHA256'] = 'f' * 64
        record = stage.load_acceptance(None, self.root, self.manifest, today=date(2026, 11, 29))
        saved = json.loads((self.root / 'acceptance.json').read_text())
        self.assertEqual(saved, record)
        self.assertEqual(saved['dmgSHA256'], 'f' * 64)
        self.assertEqual(saved['ownerWaiver']['date'], '2026-11-29')

    def test_a_malformed_existing_acceptance_file_raises_and_is_untouched(self):
        self.use_ga_version()
        target = self.root / 'acceptance.json'
        target.write_text('{not json')
        with self.assertRaisesRegex(RuntimeError, 'already holds an acceptance record'):
            stage.load_acceptance(None, self.root, self.manifest)
        self.assertEqual(target.read_text(), '{not json')

    def assert_edited_waiver_is_kept(self, edit):
        self.use_ga_version()
        stage.load_acceptance(None, self.root, self.manifest, today=date(2026, 11, 28))
        target = self.root / 'acceptance.json'
        record = json.loads(target.read_text())
        edit(record)
        target.write_text(json.dumps(record))
        before = target.read_text()
        with self.assertRaisesRegex(RuntimeError, 'already holds an acceptance record'):
            stage.load_acceptance(None, self.root, self.manifest)
        self.assertEqual(target.read_text(), before)

    def test_a_waiver_with_an_added_fresh_install_record_is_kept(self):
        self.assert_edited_waiver_is_kept(lambda r: r.update(
            freshInstall={'status': 'passed', 'machine': 'Mac', 'macOS': '26.1', 'evidence': 'ran it'}))

    def test_a_waiver_with_a_filled_check_is_kept(self):
        def fill(record):
            key = stage.ACCEPTANCE_CHECKS[0]
            record['checks'][key]['machine'] = 'Mac mini'
            record['checks'][key]['evidence'] = 'ran it by hand'
        self.assert_edited_waiver_is_kept(fill)

    def test_a_prerelease_without_an_acceptance_file_fails(self):
        with self.assertRaisesRegex(RuntimeError, 'prerelease needs --acceptance'):
            stage.load_acceptance(None, self.root, self.manifest)
        self.assertFalse((self.root / 'acceptance.json').exists())

    def waived_acceptance(self):
        record = self.beta_acceptance()
        waived = [key for key, check in record['checks'].items() if check['status'] != 'passed']
        record['ownerWaiver'] = {'by': 'Scott Benson', 'date': '2026-11-21',
                                 'reason': 'Shipping direct 1.0.0 without the hardware runs.',
                                 'checks': waived}
        return record

    def test_a_ga_with_a_complete_owner_waiver_stages_and_lists_the_waived_checks(self):
        self.use_ga_version()
        record = self.waived_acceptance()
        summary = stage.validate_acceptance(record, self.manifest)
        waived = record['ownerWaiver']['checks']
        self.assertFalse(summary['prerelease'])
        self.assertEqual(summary['ownerWaiver']['checks'], waived)
        self.assertEqual(sorted(summary['failed'] + summary['notRun']), sorted(waived))
        self.assertFalse(stage.acceptance_verified(summary))
        latest = stage.latest_metadata(self.manifest, summary)
        self.assertFalse(latest['prerelease'])
        self.assertEqual(sorted(latest['unverified']), sorted(waived))
        cask = stage.cask_text(self.manifest)
        self.assertNotRegex(cask, r'(?i)hardware|not yet verified|unverified|experimental|waive')
        self.assertNotIn('sudoRuleRevoked', cask)

    def test_a_ga_owner_waiver_must_cover_every_unpassed_check_and_nothing_else(self):
        self.use_ga_version()

        def missing_entry(record):
            record['ownerWaiver']['checks'].remove('rebootRecovery')

        def lists_a_passed_check(record):
            record['ownerWaiver']['checks'].append('stopResume')

        def unknown_check(record):
            record['ownerWaiver']['checks'].append('madeUp')

        def duplicate(record):
            record['ownerWaiver']['checks'].append('rebootRecovery')

        def blank(field):
            def mutate(record):
                record['ownerWaiver'][field] = ' '
            return mutate

        def bad_date(record):
            record['ownerWaiver']['date'] = 'yesterday'

        def not_an_object(record):
            record['ownerWaiver'] = 'yes'

        def waived_check_without_a_record(record):
            del record['checks']['rebootRecovery']

        def waived_check_without_a_status(record):
            del record['checks']['rebootRecovery']['status']

        def waived_check_without_evidence(record):
            record['checks']['rebootRecovery']['evidence'] = ' '

        for mutate in [missing_entry, lists_a_passed_check, unknown_check, duplicate, blank('by'),
                       blank('date'), blank('reason'), bad_date, not_an_object,
                       waived_check_without_a_record, waived_check_without_a_status,
                       waived_check_without_evidence]:
            with self.subTest(mutate=getattr(mutate, '__name__', 'blank')):
                record = self.waived_acceptance()
                mutate(record)
                with self.assertRaisesRegex(RuntimeError, 'waiver|acceptance'):
                    stage.validate_acceptance(record, self.manifest)

    def test_a_ga_without_a_waiver_needs_every_check_and_a_waiver_never_loosens_a_prerelease(self):
        self.use_ga_version()
        record = self.beta_acceptance()
        with self.assertRaisesRegex(RuntimeError, 'acceptance'):
            stage.validate_acceptance(record, self.manifest)
        self.assertEqual(stage.validate_acceptance(self.acceptance(), self.manifest)['passed'],
                         list(stage.ACCEPTANCE_CHECKS))

    def test_fresh_install_is_only_verified_from_recorded_evidence(self):
        self.assertFalse(stage.fresh_install_verified(self.acceptance()))
        record = self.acceptance()
        record['freshInstall'] = {'status': 'passed', 'machine': 'primary-mac', 'macOS': '26.6.2', 'evidence': 'Clean install.'}
        self.assertTrue(stage.fresh_install_verified(record))
        record['freshInstall']['evidence'] = ''
        self.assertFalse(stage.fresh_install_verified(record))

    def test_latest_metadata_names_the_unverified_checks(self):
        summary = stage.validate_acceptance(self.beta_acceptance(), self.manifest)
        latest = stage.latest_metadata(self.manifest, summary)
        self.assertTrue(latest['prerelease'])
        self.assertEqual(latest['unverified'], summary['failed'] + summary['notRun'])
        self.assertIn('sudoRuleRevoked', latest['unverified'])
        self.use_ga_version()
        ga = stage.latest_metadata(self.manifest, stage.validate_acceptance(self.acceptance(), self.manifest))
        self.assertFalse(ga['prerelease'])
        self.assertEqual(ga['unverified'], [])

    def test_public_manifest_is_only_verified_when_nothing_is_unverified(self):
        for record, verified in [(self.beta_acceptance(), False), (self.acceptance(), True)]:
            summary = stage.validate_acceptance(record, self.manifest)
            self.assertEqual(stage.acceptance_verified(summary), verified)

    def test_latest_metadata_uses_the_accepted_dmg(self):
        latest = stage.latest_metadata(self.manifest, stage.validate_acceptance(self.acceptance(), self.manifest))
        self.assertTrue(latest['released'])
        self.assertEqual(latest['downloadURL'], './releases/1.0.0-beta.1/' + self.manifest['dmg'])
        self.assertEqual(latest['sha256'], self.manifest['dmgSHA256'])

    def test_a_failed_immutable_asset_check_cannot_change_the_feed_or_latest(self):
        staged = self.root / 'staged'
        retained = self.root / 'retained'
        for base, content in [(staged, b'new'), (retained, b'original')]:
            (base / 'updates').mkdir(parents=True)
            (base / 'releases/1.0.0').mkdir(parents=True)
            (base / 'updates/appcast.xml').write_bytes(content)
            (base / 'releases/latest.json').write_bytes(content)
            (base / 'releases/1.0.0/Dilated.dmg').write_bytes(content)
        with self.assertRaisesRegex(RuntimeError, 'immutable'):
            stage.retain_public_assets(staged, retained)
        self.assertEqual((retained / 'updates/appcast.xml').read_bytes(), b'original')
        self.assertEqual((retained / 'releases/latest.json').read_bytes(), b'original')

    def live(self, version):
        def fetch(path):
            if path == '/releases/latest.json':
                return json.dumps({'version': version})
            return '<rss><channel></channel></rss>'
        return fetch

    def test_empty_public_dir_warns_when_the_live_site_has_a_release(self):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            stage.warn_if_history_missing(self.root / 'fresh', self.live('1.0.0-beta.9'))
        self.assertIn('WARNING', stderr.getvalue())
        self.assertIn('1.0.0-beta.9', stderr.getvalue())

    def test_no_warning_with_history_or_when_the_live_site_is_empty_or_down(self):
        kept = self.root / 'kept/releases/1.0.0'
        kept.mkdir(parents=True)
        (kept / 'release-manifest.json').write_text(json.dumps({'version': '1.0.0'}))

        def down(path):
            raise OSError('down')
        for directory, fetch in [('kept', self.live('1.0.0')), ('fresh', self.live(None)), ('fresh', down)]:
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                stage.warn_if_history_missing(self.root / directory, fetch)
            self.assertEqual(stderr.getvalue(), '')

    def test_live_releases_collects_versions_from_latest_and_the_appcast(self):
        def fetch(path):
            if path == '/releases/latest.json':
                return json.dumps({'version': 'b2'})
            return ('<rss><channel><item><enclosure url="https://dilated.app/releases/b1/D.zip"/></item>'
                    '<item><enclosure url="https://dilated.app/releases/b2/D.zip"/></item></channel></rss>')
        self.assertEqual(stage.live_releases(fetch), ('b2', {'b1', 'b2'}))

    def test_release_directories_count_only_dirs_with_a_matching_manifest(self):
        releases = self.root / 'public/releases'
        good = releases / '1.0.0'
        good.mkdir(parents=True)
        (good / 'release-manifest.json').write_text(json.dumps({'version': '1.0.0'}))
        (releases / '0.9.0').mkdir()
        mismatched = releases / '0.8.0'
        mismatched.mkdir()
        (mismatched / 'release-manifest.json').write_text(json.dumps({'version': '0.7.0'}))
        broken = releases / '0.6.0'
        broken.mkdir()
        (broken / 'release-manifest.json').write_text('not json')
        self.assertEqual(stage.release_directories(self.root / 'public'), {'1.0.0'})

    def test_a_dir_without_a_valid_manifest_still_warns_about_missing_history(self):
        (self.root / 'bare/releases/1.0.0').mkdir(parents=True)
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            stage.warn_if_history_missing(self.root / 'bare', self.live('1.0.0'))
        self.assertIn('WARNING', stderr.getvalue())

    def retained(self, version, build):
        directory = self.root / 'public/releases' / version
        directory.mkdir(parents=True, exist_ok=True)
        (directory / 'release-manifest.json').write_text(json.dumps({'version': version, 'build': build}))
        return self.root / 'public'

    def no_live(self, path):
        raise OSError('down')

    def test_a_new_version_must_have_a_higher_build_than_every_retained_release(self):
        public = self.retained('2.1.1', '25')
        with self.assertRaisesRegex(RuntimeError, r'greater than every published build \(2\.1\.1 has 25\)'):
            stage.validate_build_monotonic(public, '2.1.2', '25', self.no_live)
        with self.assertRaisesRegex(RuntimeError, 'greater than every published build'):
            stage.validate_build_monotonic(public, '2.1.2', '24', self.no_live)
        stage.validate_build_monotonic(public, '2.1.2', '26', self.no_live)

    def test_an_empty_public_dir_or_unreadable_manifest_does_not_block_a_build(self):
        stage.validate_build_monotonic(self.root / 'fresh', '1.0.0', '1', self.no_live)
        public = self.root / 'public'
        (public / 'releases/0.9.0').mkdir(parents=True)
        (public / 'releases/0.9.0/release-manifest.json').write_text('not json')
        stage.validate_build_monotonic(public, '1.0.0', '1', self.no_live)

    def test_restaging_a_version_keeps_its_own_build(self):
        public = self.retained('2.1.1', '25')
        stage.validate_build_monotonic(public, '2.1.1', '25', self.no_live)
        with self.assertRaisesRegex(RuntimeError, '2.1.1'):
            stage.validate_build_monotonic(public, '2.1.1', '26', self.no_live)

    def test_the_live_latest_build_is_checked_too(self):
        def live(path):
            return json.dumps({'version': '2.1.1', 'build': '25'})
        with self.assertRaisesRegex(RuntimeError, r'2\.1\.1 has 25'):
            stage.validate_build_monotonic(self.root / 'fresh', '2.1.2', '25', live)
        stage.validate_build_monotonic(self.root / 'fresh', '2.1.2', '26', live)
        stage.validate_build_monotonic(self.root / 'fresh', '2.1.1', '25', live)


if __name__ == '__main__':
    unittest.main()


class UpdatePolicyTests(unittest.TestCase):
    KEY = 'public-key'

    def info(self):
        return {
            'SUPublicEDKey': self.KEY, 'SURequireSignedFeed': True,
            'SUVerifyUpdateBeforeExtraction': True, 'SURequireFeedBundleIdentifier': True,
            'SUAllowsPackageUpdates': False, 'SUAllowsKeyRotationBeforeExtraction': False,
            'DilatedUpdatesEnabled': True, 'SUSignedFeedFailureExpirationInterval': 0,
            'SUFeedURL': 'https://dilated.app/updates/appcast.xml',
        }

    def test_accepts_hardened_info(self):
        stage.validate_update_policy(self.info(), self.KEY)

    def test_rejects_missing_or_wrong_hardening_keys(self):
        for key, wrong in [
            ('SURequireFeedBundleIdentifier', False), ('SUAllowsPackageUpdates', True),
            ('SUAllowsKeyRotationBeforeExtraction', True),
        ]:
            with self.subTest(key=key, case='missing'):
                info = self.info()
                del info[key]
                with self.assertRaises(RuntimeError):
                    stage.validate_update_policy(info, self.KEY)
            with self.subTest(key=key, case='wrong'):
                info = self.info()
                info[key] = wrong
                with self.assertRaises(RuntimeError):
                    stage.validate_update_policy(info, self.KEY)


class FeedBundleIdentifierTests(unittest.TestCase):
    FEED = ('<?xml version="1.0"?><rss version="2.0" '
            'xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>'
            '<title>Dilated</title>{element}<item><sparkle:version>2</sparkle:version></item>'
            '</channel></rss>')

    def feed(self, element):
        temp = tempfile.TemporaryDirectory(prefix='dilated-feed-test-')
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / 'appcast.xml'
        path.write_text(self.FEED.format(element=element))
        return path

    def test_matching_identifier_passes(self):
        feed = self.feed('<sparkle:bundleIdentifier>com.codeswhat.dilated</sparkle:bundleIdentifier>')
        stage.validate_feed_bundle_identifier(feed, 'com.codeswhat.dilated')

    def test_missing_element_fails(self):
        with self.assertRaises(RuntimeError):
            stage.validate_feed_bundle_identifier(self.feed(''), 'com.codeswhat.dilated')

    def test_wrong_identifier_fails(self):
        feed = self.feed('<sparkle:bundleIdentifier>com.example.other</sparkle:bundleIdentifier>')
        with self.assertRaises(RuntimeError):
            stage.validate_feed_bundle_identifier(feed, 'com.codeswhat.dilated')
