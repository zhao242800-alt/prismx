import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Cancellation token for interrupting an in-progress APK update download.
class UpdateCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final fn in List<void Function()>.of(_listeners)) {
      try {
        fn();
      } catch (_) {}
    }
    _listeners.clear();
  }
}

class UpdateCancelledException implements Exception {
  const UpdateCancelledException();

  @override
  String toString() => '已取消下载';
}

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.title,
    required this.body,
    required this.htmlUrl,
    this.publishedAt,
    this.apkDownloadUrl,
    this.apkFileName,
    this.apkSize = 0,
  });

  final String tagName;
  final String version;
  final String title;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final String? apkDownloadUrl;
  final String? apkFileName;
  final int apkSize;

  factory AppReleaseInfo.fromGitHubJson(Map<String, dynamic> json) {
    final tag = (json['tag_name'] as String? ?? '').trim();
    final normalized = UpdateService.normalizeVersion(tag);
    final rawTitle = (json['name'] as String? ?? '').trim();
    final body = (json['body'] as String? ?? '').trim();
    final htmlUrl =
        (json['html_url'] as String? ?? UpdateService.releasesUrl).trim();
    final publishedRaw = json['published_at'] as String?;
    final publishedAt =
        publishedRaw != null ? DateTime.tryParse(publishedRaw) : null;

    String? apkUrl;
    String? apkName;
    int apkSize = 0;

    final assets = json['assets'];
    if (assets is List) {
      Map<String, dynamic>? preferred;
      Map<String, dynamic>? fallback;
      for (final item in assets) {
        if (item is! Map) continue;
        final map = item.cast<String, dynamic>();
        final name = (map['name'] as String? ?? '').trim();
        final url = (map['browser_download_url'] as String? ?? '').trim();
        if (url.isEmpty || !name.toLowerCase().endsWith('.apk')) continue;
        fallback ??= map;
        if (name.toLowerCase().contains('arm64')) {
          preferred = map;
          break;
        }
      }
      final chosen = preferred ?? fallback;
      if (chosen != null) {
        apkUrl = (chosen['browser_download_url'] as String? ?? '').trim();
        apkName = (chosen['name'] as String? ?? '').trim();
        apkSize = (chosen['size'] as num?)?.toInt() ?? 0;
      }
    }

    return AppReleaseInfo(
      tagName: tag,
      version: normalized,
      title: rawTitle.isNotEmpty ? rawTitle : 'PrismX $tag',
      body: body,
      htmlUrl: htmlUrl,
      publishedAt: publishedAt,
      apkDownloadUrl: apkUrl,
      apkFileName: apkName,
      apkSize: apkSize,
    );
  }
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.release,
    required this.hasUpdate,
  });

  final String currentVersion;
  final AppReleaseInfo release;
  final bool hasUpdate;
}

class UpdateService {
  static const String repoOwner = 'zhao242800-alt';
  static const String repoName = 'prismx';
  static const String repoUrl = 'https://github.com/$repoOwner/$repoName';
  static const String releasesUrl = '$repoUrl/releases';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  /// Fallback mirror prefixes used only when direct GitHub asset download fails
  /// (e.g. `release-assets.githubusercontent.com` is blocked in mainland China).
  /// Downloaded APKs are still verified for ZIP magic header, exact file size,
  /// and Android's package signing certificate check on install.
  static const List<String> _githubMirrorPrefixes = [
    'https://gh-proxy.com/',
    'https://gh-proxy.org/',
    'https://hk.gh-proxy.com/',
  ];

  /// Builds ordered download attempts `(url, useProxy)` for a release APK URL.
  static List<({String url, bool useProxy})> buildDownloadCandidates(
    String url, {
    String proxyUrl = '',
  }) {
    final trimmed = url.trim();
    final hasProxy = proxyUrl.trim().isNotEmpty;
    final candidates = <({String url, bool useProxy})>[];
    if (hasProxy) {
      candidates.add((url: trimmed, useProxy: true));
    }
    candidates.add((url: trimmed, useProxy: false));
    if (trimmed.startsWith('https://github.com/')) {
      for (final prefix in _githubMirrorPrefixes) {
        candidates.add((url: '$prefix$trimmed', useProxy: false));
      }
    }
    return candidates;
  }

  /// Strips a leading `v`/`V` and any `+build` metadata.
  static String normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1);
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) {
      s = s.substring(0, plusIdx);
    }
    return s.trim();
  }

  /// Compares two semantic version strings (e.g. `1.1.0` vs `v1.2.0-beta.1`).
  /// Returns `< 0` if [a] < [b], `0` if equal, `> 0` if [a] > [b].
  static int compareVersions(String a, String b) {
    final na = normalizeVersion(a);
    final nb = normalizeVersion(b);
    if (na == nb) return 0;

    final (coreA, preA) = _splitPreRelease(na);
    final (coreB, preB) = _splitPreRelease(nb);

    final partsA = coreA.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final partsB = coreB.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final maxLen =
        partsA.length > partsB.length ? partsA.length : partsB.length;
    for (var i = 0; i < maxLen; i++) {
      final va = i < partsA.length ? partsA[i] : 0;
      final vb = i < partsB.length ? partsB[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }

    // Stable release is newer than a pre-release of the same version.
    if (preA.isEmpty && preB.isEmpty) return 0;
    if (preA.isEmpty) return 1;
    if (preB.isEmpty) return -1;

    final idsA = preA.split('.');
    final idsB = preB.split('.');
    final preMax = idsA.length > idsB.length ? idsA.length : idsB.length;
    for (var i = 0; i < preMax; i++) {
      if (i >= idsA.length) return -1;
      if (i >= idsB.length) return 1;
      final ia = int.tryParse(idsA[i]);
      final ib = int.tryParse(idsB[i]);
      if (ia != null && ib != null) {
        if (ia != ib) return ia.compareTo(ib);
      } else {
        final cmp = idsA[i].compareTo(idsB[i]);
        if (cmp != 0) return cmp;
      }
    }
    return 0;
  }

  static (String, String) _splitPreRelease(String version) {
    final dashIdx = version.indexOf('-');
    if (dashIdx < 0) return (version, '');
    return (version.substring(0, dashIdx), version.substring(dashIdx + 1));
  }

  static HttpClient _createClient({
    required String proxyUrl,
    required Duration connectionTimeout,
  }) {
    final client = HttpClient()..connectionTimeout = connectionTimeout;
    final trimmedProxy = proxyUrl.trim();
    if (trimmedProxy.isNotEmpty) {
      final parsed = Uri.tryParse(
        trimmedProxy.contains('://') ? trimmedProxy : 'http://$trimmedProxy',
      );
      if (parsed != null &&
          parsed.host.isNotEmpty &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        final hostPort =
            parsed.hasPort ? '${parsed.host}:${parsed.port}' : parsed.host;
        client.findProxy = (_) => 'PROXY $hostPort';
      }
    }
    return client;
  }

  static Future<UpdateCheckResult> checkLatestRelease({
    required String currentVersion,
    String proxyUrl = '',
  }) async {
    final client = _createClient(
      proxyUrl: proxyUrl,
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final request = await client
          .getUrl(Uri.parse(latestReleaseApiUrl))
          .timeout(const Duration(seconds: 12));
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(HttpHeaders.userAgentHeader, 'PrismX/$currentVersion');
      final response = await request.close().timeout(const Duration(seconds: 12));
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 12));

      if (response.statusCode == 404) {
        throw const HttpException('仓库暂未发布任何版本');
      }
      if (response.statusCode == 403) {
        throw const HttpException('GitHub API 请求受限，请稍后再试');
      }
      if (response.statusCode != 200) {
        throw HttpException('服务器返回错误 (${response.statusCode})');
      }

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('更新数据格式异常');
      }
      final release = AppReleaseInfo.fromGitHubJson(decoded);
      if (release.version.isEmpty) {
        throw const FormatException('未能解析最新版本号');
      }
      final hasUpdate = compareVersions(release.version, currentVersion) > 0;
      return UpdateCheckResult(
        currentVersion: normalizeVersion(currentVersion),
        release: release,
        hasUpdate: hasUpdate,
      );
    } on TimeoutException {
      throw const HttpException('连接超时，请检查网络或代理设置');
    } on SocketException {
      throw const HttpException('网络连接失败，请检查网络或代理设置');
    } finally {
      client.close(force: true);
    }
  }

  static Future<File> downloadApk({
    required String url,
    required String cacheDir,
    required String fileName,
    String proxyUrl = '',
    int expectedSize = 0,
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    final rawSafe = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final safeName =
        (rawSafe.isEmpty || rawSafe == '.' || rawSafe == '..')
        ? 'update.apk'
        : rawSafe;
    final updatesDir = Directory('$cacheDir/updates');
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    final finalFile = File('${updatesDir.path}/$safeName');
    final partFile = File('${updatesDir.path}/$safeName.part');

    final candidates = buildDownloadCandidates(url, proxyUrl: proxyUrl);
    Object? lastError;

    for (final candidate in candidates) {
      if (cancelToken?.isCancelled == true) {
        throw const UpdateCancelledException();
      }
      try {
        await _downloadSingleCandidate(
          url: candidate.url,
          proxyUrl: candidate.useProxy ? proxyUrl : '',
          partFile: partFile,
          expectedSize: expectedSize,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );

        if (cancelToken?.isCancelled == true) {
          throw const UpdateCancelledException();
        }
        // Clean up stale APKs from previous updates so cache doesn't grow unbounded.
        try {
          await for (final entity in updatesDir.list()) {
            if (entity is File && entity.path != partFile.path) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        } catch (_) {}
        return await partFile.rename(finalFile.path);
      } on UpdateCancelledException {
        if (await partFile.exists()) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
        rethrow;
      } catch (e) {
        if (await partFile.exists()) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
        if (cancelToken?.isCancelled == true) {
          throw const UpdateCancelledException();
        }
        lastError = e;
      }
    }

    if (lastError is TimeoutException) {
      throw const HttpException('下载超时，可尝试在浏览器中打开下载');
    }
    if (lastError is SocketException) {
      throw const HttpException('网络连接中断，请检查网络或代理设置');
    }
    if (lastError is HttpException) {
      throw lastError;
    }
    throw HttpException('下载安装包失败：${lastError ?? '未知网络错误'}');
  }

  static Future<void> _downloadSingleCandidate({
    required String url,
    required String proxyUrl,
    required File partFile,
    required int expectedSize,
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    if (await partFile.exists()) {
      await partFile.delete();
    }

    var received = 0;
    var total = expectedSize > 0 ? expectedSize : -1;
    var checkedHeader = false;

    for (var attempt = 0; attempt < 2; attempt++) {
      if (cancelToken?.isCancelled == true) {
        throw const UpdateCancelledException();
      }
      final client = _createClient(
        proxyUrl: proxyUrl,
        connectionTimeout: const Duration(seconds: 12),
      );
      void onCancel() => client.close(force: true);
      cancelToken?.addListener(onCancel);
      IOSink? sink;
      try {
        if (received == 0) {
          onProgress?.call(0, total);
        }
        final request = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 12));
        request.followRedirects = true;
        request.maxRedirects = 8;
        request.headers.set(HttpHeaders.userAgentHeader, 'PrismX-Updater');
        if (received > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
        }
        final response = await request
            .close()
            .timeout(const Duration(seconds: 15));

        final isResume = received > 0 && response.statusCode == 206;
        if (received > 0 && response.statusCode == 200) {
          // Server ignored Range; restart cleanly from 0.
          received = 0;
          checkedHeader = false;
        } else if (!isResume &&
            (response.statusCode < 200 || response.statusCode >= 300)) {
          throw HttpException('下载安装包失败 (${response.statusCode})');
        }

        final contentType =
            response.headers.contentType?.mimeType.toLowerCase() ?? '';
        if (contentType.startsWith('text/')) {
          throw HttpException('镜像返回异常内容 ($contentType)');
        }

        if (isResume && response.contentLength > 0) {
          total = received + response.contentLength;
        } else if (!isResume && response.contentLength > 0) {
          total = response.contentLength;
        }

        sink = partFile.openWrite(
          mode: isResume ? FileMode.append : FileMode.write,
        );
        final headerProbe = <int>[];

        await for (final chunk in response.timeout(
          const Duration(seconds: 25),
        )) {
          if (cancelToken?.isCancelled == true) {
            throw const UpdateCancelledException();
          }
          if (!checkedHeader) {
            headerProbe.addAll(chunk);
            if (headerProbe.length >= 4) {
              checkedHeader = true;
              // APK is a ZIP archive starting with PK\x03\x04.
              if (headerProbe[0] != 0x50 ||
                  headerProbe[1] != 0x4B ||
                  headerProbe[2] != 0x03 ||
                  headerProbe[3] != 0x04) {
                throw const HttpException('下载的文件不是有效的 APK 安装包');
              }
            }
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }

        await sink.flush();
        await sink.close();
        sink = null;

        if (!checkedHeader || received == 0) {
          throw const HttpException('下载的安装包内容不完整');
        }
        if (expectedSize > 0 && received != expectedSize) {
          throw HttpException(
            '安装包大小校验不一致 ($received / $expectedSize bytes)',
          );
        }
        return;
      } catch (e) {
        if (sink != null) {
          try {
            await sink.flush();
            await sink.close();
          } catch (_) {}
        }
        if (cancelToken?.isCancelled == true) {
          throw const UpdateCancelledException();
        }
        // Allow one mid-stream resume retry only if some bytes were received.
        final canResume =
            attempt == 0 &&
            received > 0 &&
            (e is SocketException ||
                e is TimeoutException ||
                e is HttpException && e.message.contains('Connection closed'));
        if (!canResume) {
          rethrow;
        }
      } finally {
        cancelToken?.removeListener(onCancel);
        client.close(force: true);
      }
    }
  }
}
