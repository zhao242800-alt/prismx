import 'package:flutter_test/flutter_test.dart';
import 'package:prismx/services/update_service.dart';

void main() {
  group('UpdateService.normalizeVersion', () {
    test('strips leading v and build metadata', () {
      expect(UpdateService.normalizeVersion('v1.2.3'), '1.2.3');
      expect(UpdateService.normalizeVersion('V1.2.3+10'), '1.2.3');
      expect(UpdateService.normalizeVersion(' 1.1.0+2 '), '1.1.0');
    });
  });

  group('UpdateService.compareVersions', () {
    test('compares standard semantic versions', () {
      expect(UpdateService.compareVersions('1.1.0', '1.1.0'), 0);
      expect(UpdateService.compareVersions('v1.1.0', '1.1.0+2'), 0);
      expect(UpdateService.compareVersions('1.2.0', '1.1.9'), greaterThan(0));
      expect(UpdateService.compareVersions('1.10.0', '1.2.0'), greaterThan(0));
      expect(UpdateService.compareVersions('1.1.0', '1.1.1'), lessThan(0));
      expect(UpdateService.compareVersions('2.0', '1.9.9'), greaterThan(0));
    });

    test('treats stable release as newer than pre-release', () {
      expect(
        UpdateService.compareVersions('1.2.0', '1.2.0-beta.1'),
        greaterThan(0),
      );
      expect(
        UpdateService.compareVersions('1.2.0-beta.2', '1.2.0-beta.1'),
        greaterThan(0),
      );
      expect(
        UpdateService.compareVersions('1.2.0-beta.1', '1.2.0'),
        lessThan(0),
      );
    });
  });

  group('AppReleaseInfo.fromGitHubJson', () {
    test('prefers arm64-v8a apk asset when multiple assets exist', () {
      final info = AppReleaseInfo.fromGitHubJson({
        'tag_name': 'v1.2.0',
        'name': 'PrismX v1.2.0',
        'body': 'Release notes',
        'html_url': 'https://github.com/zhao242800-alt/prismx/releases/tag/v1.2.0',
        'published_at': '2026-12-27T00:00:00Z',
        'assets': [
          {
            'name': 'checksums.txt',
            'browser_download_url': 'https://example.com/checksums.txt',
            'size': 128,
          },
          {
            'name': 'PrismX-v1.2.0-universal.apk',
            'browser_download_url': 'https://example.com/universal.apk',
            'size': 40000000,
          },
          {
            'name': 'PrismX-v1.2.0-arm64-v8a.apk',
            'browser_download_url': 'https://example.com/arm64.apk',
            'size': 25000000,
          },
        ],
      });

      expect(info.version, '1.2.0');
      expect(info.title, 'PrismX v1.2.0');
      expect(info.apkFileName, 'PrismX-v1.2.0-arm64-v8a.apk');
      expect(info.apkDownloadUrl, 'https://example.com/arm64.apk');
      expect(info.apkSize, 25000000);
    });

    test('falls back to non-arm64 apk asset if no arm64 asset exists', () {
      final info = AppReleaseInfo.fromGitHubJson({
        'tag_name': 'v1.2.0',
        'assets': [
          {
            'name': 'PrismX-v1.2.0.apk',
            'browser_download_url': 'https://example.com/app.apk',
            'size': 20000000,
          },
        ],
      });

      expect(info.apkFileName, 'PrismX-v1.2.0.apk');
      expect(info.apkDownloadUrl, 'https://example.com/app.apk');
    });
  });

  group('UpdateService.buildDownloadCandidates', () {
    test('adds GitHub mirror fallbacks after direct URL', () {
      const ghUrl =
          'https://github.com/zhao242800-alt/prismx/releases/download/v1.2.1/PrismX-v1.2.1-arm64-v8a.apk';
      final list = UpdateService.buildDownloadCandidates(ghUrl);
      expect(list.first.url, ghUrl);
      expect(list.first.useProxy, isFalse);
      expect(list.length, greaterThan(1));
      expect(list[1].url, contains(ghUrl));
      expect(list[1].useProxy, isFalse);
    });

    test('tries configured proxy first before direct and mirrors', () {
      const ghUrl =
          'https://github.com/zhao242800-alt/prismx/releases/download/v1.2.1/PrismX-v1.2.1-arm64-v8a.apk';
      final list = UpdateService.buildDownloadCandidates(
        ghUrl,
        proxyUrl: 'http://127.0.0.1:7890',
      );
      expect(list[0], (url: ghUrl, useProxy: true));
      expect(list[1], (url: ghUrl, useProxy: false));
      expect(list.length, greaterThan(2));
    });
  });
}
